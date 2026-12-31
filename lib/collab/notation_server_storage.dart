import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../cloudsync/cloud_folder.dart';
import '../data/app_secure_storage.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../sync/caldav_service.dart' show SecretStore, KeystoreSecretStore;
import 'notation_server_account.dart';
import 'notation_server_admin.dart';

/// The account on a Notation Server and the cloud folder it gives (the `/api/store` endpoints): address, user name and mode are settings,
/// the token of this device is in the keystore. See [NotationServerAccount] for signing in and up.
class NotationServerStorage extends ChangeNotifier {
  static const capabilities = CloudCapabilities(conditionalWrites: true, changeStamps: true, liveRooms: true);

  static const _kAddress = 'nserver_address';
  static const _kUsername = 'nserver_username';
  static const _kMode = 'nserver_mode';
  static const _kDevice = 'nserver_device_id';
  static const _kAdmin = 'nserver_admin';

  final SettingsRepository? _settings;
  final SecretStore _secret;
  final Dio? _dio;

  /// A cost that tests make low; the app uses the standard one.
  final NotationServerAccount account;

  String? _address, _username, _token, _deviceId;
  String _mode = 'blind';
  bool? _isAdmin;

  NotationServerStorage(this._settings, {SecretStore? secret, Dio? dio, NotationServerAccount? account})
      : _secret = secret ?? const KeystoreSecretStore(appSecureStorage, 'notation_server_token'),
        _dio = dio,
        account = account ?? NotationServerAccount(dio: dio);

  String get label => tr('Notation server');

  /// The normalised address, e.g. `https://notes.example.org`.
  String? get address => _address;
  String? get username => _username;

  /// `blind` (the app seals what it uploads) or `transparent` (the server can read it).
  String get mode => _mode;
  String? get deviceId => _deviceId;
  String? get token => _token;

  /// Whether the account is an admin of the server: from the sign-in, or from the one probe made later ([refreshAdmin]); null when not told yet.
  bool? get isAdmin => _isAdmin;

  /// The admin API of this server with this account's token; null when there is no account.
  NotationServerAdmin? admin() => _address == null || _token == null ? null : NotationServerAdmin(address: _address!, token: _token!, dio: _client);

  /// Asks the server once whether this account is an admin (the stats answer, or 403), unless that is known. Never throws.
  Future<void> refreshAdmin({bool force = false}) async {
    if (_isAdmin != null && !force) return;
    final a = admin();
    if (a == null) return;
    final r = await a.probe();
    if (r != null && r != _isAdmin) await _setAdmin(r);
  }

  Future<void> _setAdmin(bool v) async {
    _isAdmin = v;
    await _settings?.set(_kAdmin, v ? '1' : '0');
    notifyListeners();
  }

  bool get available => _address != null && _token != null;

  String get unavailableReason => tr('Sign in to the Notation Server in the settings first.');

  /// The signalling address of this server for the device sync and the live sessions between devices: `wss://host/api` (its
  /// `/sync/<room>` and `/live/<room>` are there). Null when there is no account.
  String? get signalAddress => _address == null ? null : '${_address!.replaceFirst(RegExp(r'^http', caseSensitive: false), 'ws')}/api';

  /// The token for a WebSocket to [uri] when that is this server's own `/api` (never for another host or a weaker scheme), else null.
  String? tokenFor(Uri uri) {
    final a = _address, t = _token;
    if (a == null || t == null) return null;
    final base = Uri.tryParse(a);
    int portOf(Uri u) => u.hasPort ? u.port : (u.scheme == 'https' || u.scheme == 'wss' ? 443 : 80);
    if (base == null || (base.scheme != 'https' && base.scheme != 'http')) return null;
    if (uri.scheme != (base.scheme == 'https' ? 'wss' : 'ws')) return null;
    if (uri.host != base.host || portOf(uri) != portOf(base)) return null;
    final prefix = base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : base.path;
    return uri.path.startsWith('$prefix/api/') ? t : null;
  }

  /// Whether [address] is the server of the signed-in account.
  bool isSignalAddress(String? server) => server != null && signalAddress != null && server.replaceFirst(RegExp(r'/+$'), '') == signalAddress;

  /// Throws, with words, unless this account can join live rooms of the server: signed in and the server says
  /// it hosts live rooms (`transparent_rooms` or `blind_rooms` in `/api/info`).
  Future<void> requireRooms() async {
    final a = _address;
    if (a == null || _token == null) throw ServerException(unavailableReason);
    final info = await account.info(a);
    if (!info.hasAnyRooms) throw ServerException(tr('This server does not host live sessions right now.'));
  }

  /// Whether the live rooms can be offered (no request: what [requireRooms] checks first).
  bool get roomsPossible => available;

  Future<void> load() async {
    final s = _settings;
    if (s == null) return;
    _address = await s.get(_kAddress);
    _username = await s.get(_kUsername);
    _mode = await s.get(_kMode) ?? 'blind';
    _deviceId = await s.get(_kDevice);
    final adm = await s.get(_kAdmin);
    _isAdmin = adm == null ? null : adm == '1';
    _token = await _secret.read();
    notifyListeners();
  }

  /// Keeps the account after a sign-in or sign-up.
  Future<void> save(String address, ServerSession session) async {
    final s = _settings;
    if (s != null) {
      await s.set(_kAddress, address);
      await s.set(_kUsername, session.username);
      await s.set(_kMode, session.mode);
      await s.set(_kDevice, session.deviceId);
      await s.set(_kAdmin, session.isAdmin ? '1' : '0');
    }
    await _secret.write(session.token);
    _address = address;
    _username = session.username;
    _mode = session.mode;
    _deviceId = session.deviceId;
    _isAdmin = session.isAdmin;
    _token = session.token;
    notifyListeners();
  }

  /// Forgets the account on this device (see [signOut] to revoke the token on the server first).
  Future<void> remove() async {
    final s = _settings;
    if (s != null) {
      for (final k in [_kAddress, _kUsername, _kMode, _kDevice, _kAdmin]) {
        await s.remove(k);
      }
    }
    await _secret.delete();
    _address = _username = _token = _deviceId = null;
    _isAdmin = null;
    _mode = 'blind';
    notifyListeners();
  }

  /// Revokes this device's token on the server (if it can be reached) and forgets the account here.
  Future<void> signOut() async {
    final a = _address, t = _token;
    // forgotten here first, so an unreachable server can never keep the account from being removed
    await remove();
    if (a != null && t != null) {
      try {
        await account.logout(a, t).timeout(const Duration(seconds: 5));
      } catch (_) {
        // (offline: the token stays valid on the server until it is revoked from another device)
      }
    }
  }

  Dio? _made;
  Dio get _client =>
      _dio ??
      (_made ??= Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(minutes: 2),
        sendTimeout: const Duration(minutes: 5),
      )));

  /// A folder (a directory of the account) for the sync of the library (see `FolderSync`).
  CloudFolder folderFor(String name) => ServerFolder(this, name);

  /// The folder another account shared with this one (`/api/store/shared/<id>`); its paths start at the shared folder.
  CloudFolder sharedFolder(String shareId) => ServerFolder(this, '', route: '/shared/${Uri.encodeComponent(shareId)}');

  /// The HTTP client of the account, for the sharing calls (`NotationServerShares`).
  Dio get http => _client;
}

/// The directory [_name] of the account on the server as a [CloudFolder] with conditional writes (ETag, `If-Match`).
class ServerFolder implements CloudFolder, ConditionalFolder {
  final NotationServerStorage _storage;
  final String _name;

  /// What comes after `/api/store` in the address of every call: empty for the account's own files, `/shared/<id>` for a share.
  final String _route;

  ServerFolder(this._storage, this._name, {String route = ''}) : _route = route;

  @override
  String get label => _storage.label;

  String _full(String path) => _name.isEmpty ? path : (path.isEmpty ? _name : '$_name/$path');

  ({String base, String token}) _account() {
    final a = _storage._address, t = _storage._token;
    if (a == null || t == null) throw CloudAccountMissing(_storage.unavailableReason);
    return (base: '$a/api/store$_route', token: t);
  }

  static String _quote(String etag) => etag == '*' ? etag : '"${etag.replaceAll('"', '')}"';

  Future<Response<List<int>>> _send(String method, String url, {Object? body, Map<String, Object?>? query, Map<String, String> headers = const {}, bool json = false}) {
    final a = _account();
    return _storage._client.request<List<int>>(
      url.startsWith('/') ? '${a.base}$url' : url,
      data: body,
      queryParameters: query,
      options: Options(
        method: method,
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
        headers: {'Authorization': 'Bearer ${a.token}', ...headers, if (body != null) 'Content-Type': json ? 'application/json' : 'application/octet-stream'},
      ),
    );
  }

  String _fileUrl(String path) => '/file/${_full(path).split('/').map(Uri.encodeComponent).join('/')}';

  static Duration? _parseRetryAfter(String? header) {
    if (header == null) return null;
    final seconds = double.tryParse(header.trim());
    if (seconds == null || seconds.isNaN || seconds.isInfinite || seconds < 0) return null;
    return Duration(milliseconds: (seconds * 1000).round());
  }

  CloudFolderException _fail(Response<List<int>> r) {
    final header = r.headers.value('retry-after');
    final base = serverFailure(r.statusCode, r.data, retryAfter: header);
    final retryAfter = _parseRetryAfter(header);
    if (retryAfter == null || base is CloudWriteConflict) return base;
    return CloudFolderException(base.message, base.status, retryAfter);
  }

  Map<String, dynamic> _json(Response<List<int>> r) {
    if (r.statusCode != 200) throw _fail(r);
    try {
      final decoded = jsonDecode(utf8.decode(r.data ?? const [], allowMalformed: true));
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    throw CloudFolderException(tr('The server answered with an error ({code}).', {'code': r.statusCode}), r.statusCode);
  }

  @override
  Future<List<String>> list(String dir) async {
    final j = _json(await _send('GET', '/list', query: {'dir': _full(dir)}));
    final entries = j['entries'];
    if (entries is! List) {
      throw CloudFolderException(tr('The server answered with an error ({code}).', {'code': 200}), 200);
    }
    final out = <String>[];
    for (final e in entries) {
      if (e is! Map || e['name'] is! String) {
        throw CloudFolderException(tr('The server answered with an error ({code}).', {'code': 200}), 200);
      }
      if (e['type'] != 'dir') out.add(e['name'] as String); // (the files directly in it, as [CloudFolder.list] says)
    }
    return out;
  }

  @override
  Future<Map<String, String>?> stamps(String dir) async {
    final j = _json(await _send('GET', '/stamps', query: {'dir': _full(dir)}));
    final raw = j['stamps'];
    if (raw is! Map) {
      throw CloudFolderException(tr('The server answered with an error ({code}).', {'code': 200}), 200);
    }
    return {for (final e in raw.entries) '${e.key}': '${e.value}'};
  }

  @override
  Future<Uint8List?> read(String path) async {
    final r = await _send('GET', _fileUrl(path));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200 || r.data == null) throw _fail(r);
    return Uint8List.fromList(r.data!);
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final r = await _send('PUT', _fileUrl(path), body: bytes);
    if (r.statusCode != 200) throw _fail(r);
  }

  @override
  Future<void> writeIfMatch(String path, Uint8List bytes, String etag) async {
    final r = await _send('PUT', _fileUrl(path), body: bytes, headers: {'If-Match': _quote(etag)});
    if (r.statusCode != 200) throw _fail(r);
  }

  @override
  Future<void> delete(String path) async {
    final r = await _send('DELETE', _fileUrl(path));
    if (r.statusCode != 204 && r.statusCode != 200) throw _fail(r);
  }

  @override
  Future<void> deleteIfMatch(String path, String etag) async {
    final r = await _send('DELETE', _fileUrl(path), headers: {'If-Match': _quote(etag)});
    if (r.statusCode != 204 && r.statusCode != 200) throw _fail(r);
  }

  @override
  Future<void> move(String from, String to) async {
    if (from == to) return;
    final r = await _send('POST', '/move', body: jsonEncode({'from': _full(from), 'to': _full(to)}), json: true);
    if (r.statusCode != 204 && r.statusCode != 200) throw _fail(r);
  }
}
