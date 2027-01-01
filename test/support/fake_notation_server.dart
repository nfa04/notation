import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:dio/dio.dart';

/// A Notation Server in memory behind a Dio adapter (no socket): the account endpoints and the store, with the answers of
/// `docs/server/api.md` of the server. Only what the tests need.
class FakeNotationServer implements HttpClientAdapter {
  final Map<String, Uint8List> files = {};
  final Map<String, Map<String, dynamic>> users = {}; // name -> {auth_key, keybag, mode}
  final Map<String, String> tokens = {}; // token -> user
  final Map<String, String> tokenDevice = {};
  final Set<String> invites = {'good-invite'};
  final List<RequestOptions> log = [];
  /// The session secret of every room (32 bytes), and what `/api/info` lists.
  Uint8List roomSecret = Uint8List.fromList(List.generate(32, (i) => i + 1));
  List<String> features = ['accounts', 'store', 'transparent_rooms', 'blind_rooms'];
  String? fallbackReason;
  bool keybagFails = false;
  int? forceStatus; // answers every store request with it
  String? forceRetryAfter;
  int maxFile = 1 << 20;
  /// share id -> the folder of the store that `/api/store/shared/<id>` leads into
  final Map<String, String> shares = {};
  int _n = 0;

  static String etagOf(List<int> b) => hash.sha256.convert(b).toString();

  ResponseBody _json(int status, Object? body, {Map<String, List<String>> headers = const {}}) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json'],
        ...headers,
      });

  ResponseBody _err(int status, String code, [String message = 'words']) => _json(status, {'error': code, 'message': message});

  String? _user(RequestOptions o) {
    final h = o.headers['Authorization'] as String?;
    if (h == null || !h.startsWith('Bearer ')) return null;
    return tokens[h.substring(7)];
  }

  String _dirEtag(String dir) {
    final prefix = dir.isEmpty ? '' : '$dir/';
    final keys = files.keys.where((k) => k.startsWith(prefix)).toList()..sort();
    return etagOf(utf8.encode(keys.map((k) => '$k=${etagOf(files[k]!)}').join('\n')));
  }

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    log.add(o);
    final path = Uri.decodeFull(o.uri.path);
    final api = path.substring(path.indexOf('/api') + 4);
    Uint8List body = Uint8List(0);
    if (requestStream != null) {
      final b = BytesBuilder();
      await for (final c in requestStream) {
        b.add(c);
      }
      body = b.takeBytes();
    }
    Map<String, dynamic> jsonBody() => jsonDecode(utf8.decode(body)) as Map<String, dynamic>;

    if (api == '/info') {
      return _json(200, {'name': 'notation-server', 'version': '0.0.1', 'edit_format_version': 1, 'features': features, 'registration': 'invite', 'max_file_bytes': maxFile});
    }
    if (api == '/auth/register' || api == '/auth/login') {
      final j = jsonBody();
      final name = (j['username'] as String).toLowerCase();
      if (api == '/auth/register') {
        if (!invites.contains(j['invite'])) return _err(403, 'invalid_invite');
        if (users.containsKey(name)) return _err(409, 'username_taken');
        if (!RegExp(r'^[a-z0-9._-]{3,32}$').hasMatch(name)) return _err(400, 'bad_username');
        invites.remove(j['invite']);
        users[name] = {'auth_key': j['auth_key'], 'keybag': j['keybag'], 'mode': j['mode']};
      } else if (users[name]?['auth_key'] != j['auth_key']) {
        return _err(401, 'invalid_credentials');
      }
      final token = 'tok${++_n}';
      tokens[token] = name;
      tokenDevice[token] = 'dev$_n';
      return _json(200, {'device_token': token, 'device_id': 'dev$_n', 'account_id': 'acc-$name', 'username': name, 'mode': users[name]!['mode'], 'is_admin': false});
    }
    final user = _user(o);
    if (user == null) return _err(401, 'unauthorized');
    final token = (o.headers['Authorization'] as String).substring(7);
    if (api == '/auth/logout') {
      tokens.remove(token);
      return ResponseBody.fromString('', 204);
    }
    if (api == '/keybag' && keybagFails) return _err(500, 'internal');
    if (api == '/room-invite') {
      final path = o.uri.queryParameters['path'] ?? '';
      if (users[user]!['mode'] != 'transparent') {
        return _json(200, {'mode': 'blind', 'path': path, 'room_path': '/api/blind-room/$path', 'frames': 'binary', 'token_subprotocol_prefix': 'notation-token.'});
      }
      if (fallbackReason != null) {
        return _json(200, {'mode': 'blind', 'fallback': true, 'fallback_reason': fallbackReason, 'path': path, 'secret': base64Url.encode(roomSecret).replaceAll('=', ''), 'room_path': '/api/blind-room/$path', 'frames': 'binary', 'token_subprotocol_prefix': 'notation-token.'});
      }
      return _json(200, {'mode': 'transparent', 'path': path, 'secret': base64Url.encode(roomSecret).replaceAll('=', ''), 'room_path': '/api/room/$path', 'frames': 'binary', 'token_subprotocol_prefix': 'notation-token.'});
    }
    if (api == '/keybag' && o.method == 'PUT') {
      final j = o.data is String ? jsonDecode(o.data as String) as Map : o.data as Map;
      final now = users[user]!['keybag_version'] as int? ?? 1;
      if (j['base_version'] != now) return _err(412, 'precondition_failed');
      users[user]!['keybag'] = j['keybag'];
      users[user]!['keybag_version'] = now + 1;
      return _json(200, {'version': now + 1});
    }
    if (api == '/keybag') return _json(200, {'keybag': users[user]!['keybag'], 'version': users[user]!['keybag_version'] ?? 1});
    if (api == '/devices') {
      return _json(200, {
        'devices': [
          for (final e in tokens.entries.where((e) => e.value == user)) {'id': tokenDevice[e.key], 'name': 'd', 'created_at': 1, 'last_seen': 2, 'current': e.key == token},
        ]
      });
    }
    if (api.startsWith('/devices/') && o.method == 'DELETE') {
      final id = api.substring(9);
      final t = tokenDevice.entries.where((e) => e.value == id && tokens[e.key] == user).map((e) => e.key).toList();
      if (t.isEmpty) return _err(404, 'not_found');
      tokens.remove(t.first);
      return ResponseBody.fromString('', 204);
    }
    if (!api.startsWith('/store/')) return _err(404, 'not_found');
    if (forceStatus != null) {
      return _json(forceStatus!, {'error': 'forced', 'message': 'forced'}, headers: {if (forceRetryAfter != null) 'retry-after': [forceRetryAfter!]});
    }
    // (the files of one account: the fake has one namespace per test)
    final q = o.uri.queryParameters;
    var store = api;
    var root = ''; // what every path of the request is below
    final shared = RegExp(r'^/store/shared/([^/]+)(/.*)$').firstMatch(api);
    if (shared != null) {
      final place = shares[shared.group(1)];
      if (place == null) return _err(404, 'not_found');
      root = '$place/';
      store = '/store${shared.group(2)}';
    }
    if (store == '/store/list' || store == '/store/stamps') {
      final asked = q['dir'] ?? '';
      final dir = asked.isEmpty && root.isNotEmpty ? root.substring(0, root.length - 1) : '$root$asked';
      final prefix = dir.isEmpty ? '' : '$dir/';
      final entries = <String, Map<String, dynamic>>{};
      for (final k in files.keys.where((k) => k.startsWith(prefix))) {
        final rest = k.substring(prefix.length);
        final i = rest.indexOf('/');
        if (i < 0) {
          entries[rest] = {'name': rest, 'type': 'file', 'size': files[k]!.length, 'etag': etagOf(files[k]!)};
        } else {
          final n = rest.substring(0, i);
          entries[n] = {'name': n, 'type': 'dir', 'size': 0, 'etag': _dirEtag('$prefix$n')};
        }
      }
      final sorted = entries.keys.toList()..sort();
      if (store == '/store/list') return _json(200, {'dir': dir, 'entries': [for (final n in sorted) entries[n]]});
      return _json(200, {'stamps': {if (entries.isNotEmpty) '': _dirEtag(dir), for (final n in sorted) n: entries[n]!['etag']}});
    }
    if (store == '/store/move') {
      final j = jsonBody();
      final from = '$root${j['from']}', to = '$root${j['to']}';
      if (to.startsWith('$from/') || from.startsWith('$to/')) return _err(400, 'move_into_itself');
      final moved = {for (final k in files.keys.where((k) => k == from || k.startsWith('$from/'))) k: files[k]!};
      if (moved.isEmpty) return ResponseBody.fromString('', 204); // (nothing is there: nothing happens)
      for (final k in moved.keys) {
        files.remove(k);
      }
      for (final e in files.keys.where((k) => k == to || k.startsWith('$to/')).toList()) {
        files.remove(e);
      }
      moved.forEach((k, v) => files['$to${k.substring(from.length)}'] = v);
      return ResponseBody.fromString('', 204);
    }
    final key = '$root${store.substring('/store/file/'.length)}';
    final ifMatch = (o.headers['If-Match'] as String?)?.replaceAll('"', '');
    final ifNone = o.headers['If-None-Match'] as String?;
    switch (o.method) {
      case 'GET':
        final f = files[key];
        if (f == null) return _err(404, 'not_found');
        return ResponseBody.fromBytes(f, 200, headers: {'etag': ['"${etagOf(f)}"']});
      case 'PUT':
        if (body.length > maxFile) return _err(413, 'file_too_large');
        final cur = files[key];
        if (ifMatch != null && (ifMatch == '*' ? cur == null : (cur == null || etagOf(cur) != ifMatch))) return _err(412, 'precondition_failed');
        if (ifNone == '*' && cur != null) return _err(412, 'precondition_failed');
        files[key] = body;
        return _json(200, {'etag': etagOf(body), 'size': body.length});
      case 'DELETE':
        final isDir = files.keys.any((k) => k.startsWith('$key/'));
        if (ifMatch != null) {
          final cur = files[key]?.let(etagOf) ?? (isDir ? _dirEtag(key) : null);
          if (cur != ifMatch) return _err(412, 'precondition_failed');
        }
        files.remove(key);
        files.removeWhere((k, _) => k.startsWith('$key/'));
        return ResponseBody.fromString('', 204);
    }
    return _err(404, 'not_found');
  }

  @override
  void close({bool force = false}) {}
}

extension<T extends Object> on T {
  R let<R>(R Function(T) f) => f(this);
}
