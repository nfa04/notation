import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../cloudsync/cloud_folder.dart';
import '../data/app_secure_storage.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../sync/caldav_service.dart' show SecretStore, KeystoreSecretStore;
import 'notation_server_account.dart';

/// The account on a Notation Server and the cloud folder it gives (the `/api/store` endpoints): address, user name and mode are settings,
/// the token of this device is in the keystore. See [NotationServerAccount] for signing in and up.
class NotationServerStorage extends ChangeNotifier {
  static const _kAddress = 'nserver_address';
  static const _kUsername = 'nserver_username';
  static const _kMode = 'nserver_mode';
  static const _kDevice = 'nserver_device_id';

  final SettingsRepository? _settings;
  final SecretStore _secret;
  final Dio? _dio;

  /// A cost that tests make low; the app uses the standard one.
  final NotationServerAccount account;

  String? _address, _username, _token, _deviceId;
  String _mode = 'blind';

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

  bool get available => _address != null && _token != null;

  String get unavailableReason => tr('Sign in to the Notation Server in the settings first.');

  Future<void> load() async {
    final s = _settings;
    if (s == null) return;
    _address = await s.get(_kAddress);
    _username = await s.get(_kUsername);
    _mode = await s.get(_kMode) ?? 'blind';
    _deviceId = await s.get(_kDevice);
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
    }
    await _secret.write(session.token);
    _address = address;
    _username = session.username;
    _mode = session.mode;
    _deviceId = session.deviceId;
    _token = session.token;
    notifyListeners();
  }

  /// Forgets the account on this device (see [signOut] to revoke the token on the server first).
  Future<void> remove() async {
    final s = _settings;
    if (s != null) {
      for (final k in [_kAddress, _kUsername, _kMode, _kDevice]) {
        await s.remove(k);
      }
    }
    await _secret.delete();
    _address = _username = _token = _deviceId = null;
    _mode = 'blind';
    notifyListeners();
  }

  /// Revokes this device's token on the server (if it can be reached) and forgets the account here.
  Future<void> signOut() async {
    final a = _address, t = _token;
    if (a != null && t != null) {
      try {
        await account.logout(a, t);
      } catch (_) {
        // (offline: the token stays valid on the server until it is revoked from another device)
      }
    }
    await remove();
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
}

/// The directory [_name] of the account on the server as a [CloudFolder] with conditional writes (ETag, `If-Match`).
class ServerFolder implements CloudFolder, ConditionalFolder {
  final NotationServerStorage _storage;
  final String _name;

  ServerFolder(this._storage, this._name);

  @override
  String get label => _storage.label;

  String _full(String path) => path.isEmpty ? _name : '$_name/$path';

  ({String base, String token}) _account() {
    final a = _storage._address, t = _storage._token;
    if (a == null || t == null) throw CloudAccountMissing(_storage.unavailableReason);
    return (base: '$a/api/store', token: t);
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

  CloudFolderException _fail(Response<List<int>> r) => serverFailure(r.statusCode, r.data, retryAfter: r.headers.value('retry-after'));

  Map<String, dynamic> _json(Response<List<int>> r) {
    if (r.statusCode != 200) throw _fail(r);
    return jsonDecode(utf8.decode(r.data ?? const [])) as Map<String, dynamic>;
  }

  @override
  Future<List<String>> list(String dir) async {
    final j = _json(await _send('GET', '/list', query: {'dir': _full(dir)}));
    return [for (final e in (j['entries'] as List? ?? const []).cast<Map<String, dynamic>>()) e['name'] as String];
  }

  @override
  Future<Map<String, String>?> stamps(String dir) async {
    final j = _json(await _send('GET', '/stamps', query: {'dir': _full(dir)}));
    return {for (final e in (j['stamps'] as Map? ?? const {}).entries) '${e.key}': '${e.value}'};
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
