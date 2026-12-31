import '../util/user_message.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;

import '../cloudsync/cloud_folder.dart';
import '../data/app_secure_storage.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../sync/caldav_service.dart' show SecretStore, KeystoreSecretStore;
import 'loopback_redirect.dart';
import 'oauth.dart';
import 'share_storage.dart';

/// Google Drive, with the one permission `https://www.googleapis.com/auth/drive.file`: the app sees only the files it made itself (or the
/// person opened with it), nothing else of the Drive, which is also why Google needs no review of the app for it.
///
/// * The sync through a cloud folder ([folderFor]) keeps its files in a folder `Notation/<name>` of the person's Drive. Drive names its
///   files by id and allows several with one name, so the folders are found by name once, remembered by id, and a folder or file that
///   was made is looked up again afterwards: if two devices made one at the same moment, all of them use the oldest.
/// * A sealed copy of a note ([store]) goes in `Notation/shared`, is made readable for anyone with the link, and is deleted again after
///   30 days.
/// * Sharing a folder with other people is not offered: with this permission the app cannot see a folder that somebody else shared
///   with the person, and a broader permission (all of the Drive) would need a security review by Google.
///
/// The return of the sign-in depends on the device: a computer gets it on a loopback address ([LoopbackRedirect]), a phone on the
/// scheme Google reserves for an app's client (`com.googleusercontent.apps.<id>:/oauth2redirect`).
class GoogleDriveStorage extends OAuthShareStorage {
  static const capabilities = CloudCapabilities.basic;

  static const keepDays = 30;
  static const scope = 'https://www.googleapis.com/auth/drive.file';

  /// The folder of the app in the person's Drive.
  static const appFolder = 'Notation';

  /// Files up to this size go up in one request (multipart); bigger ones in a resumable session, in parts of [chunk].
  static const multipartMax = 5 * 1024 * 1024;
  static const chunk = 8 * 1024 * 1024; // a multiple of 256 KiB, as Drive wants

  static const folderType = 'application/vnd.google-apps.folder';

  @override
  final PkceOAuth oauth;
  @override
  final SettingsRepository? settings;
  @override
  final String defaultClientId;
  final String _defaultSecret;
  @override
  String get settingsKey => 'googledrive_client_id';

  final Dio? _dio;
  final SecretStore _clientSecretStore;
  final String _api, _revoke;
  final bool _loopback;
  final Future<RedirectListener> Function() _listen;
  final Future<void> Function(Duration) _sleep;
  late final UploadLedger _ledger;

  /// [clientSecret] is for the client type "Desktop app" (see `collab/defaults.dart`). [apiHost] and the other addresses are for tests
  /// against a stand-in; [loopback] says whether this device signs in over a loopback address (a computer), [sleep] waits for a
  /// "slow down" of the service.
  GoogleDriveStorage({
    String clientId = '',
    String clientSecret = '',
    this.settings,
    SecretStore? store,
    SecretStore? clientSecretStore,
    Dio? dio,
    DateTime Function()? now,
    String authorizeUrl = 'https://accounts.google.com/o/oauth2/v2/auth',
    String tokenUrl = 'https://oauth2.googleapis.com/token',
    String revokeUrl = 'https://oauth2.googleapis.com/revoke',
    String apiHost = 'https://www.googleapis.com',
    bool? loopback,
    Future<RedirectListener> Function()? listen,
    Future<void> Function(Duration)? sleep,
  })  : defaultClientId = clientId,
        _defaultSecret = clientSecret,
        _dio = dio,
        _clientSecretStore = clientSecretStore ??
            (store == null ? const KeystoreSecretStore(appSecureStorage, 'google_drive_client_secret') : _DriveMemorySecret()),
        _api = apiHost,
        _revoke = revokeUrl,
        _loopback = loopback ?? (!kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)),
        _listen = listen ?? LoopbackRedirect.start,
        _sleep = sleep ?? Future<void>.delayed,
        oauth = PkceOAuth(
          authorizeUrl: authorizeUrl,
          tokenUrl: tokenUrl,
          clientId: clientId,
          redirectUri: 'notation://oauth/googledrive',
          scopes: const [scope],
          // a refresh token comes only when the person agrees again (consent), and only for offline access
          extraParams: const {'access_type': 'offline', 'prompt': 'consent'},
          tokenParams: clientSecret.isEmpty ? const {} : {'client_secret': clientSecret},
          store: store ?? const KeystoreSecretStore(appSecureStorage, 'googledrive_tokens'),
          dio: dio,
          now: now,
        ) {
    _ledger = UploadLedger(settings, 'googledrive_uploads', now: now);
  }

  @override
  String get label => 'Google Drive';

  @override
  String get redirectName => 'googledrive';

  @override
  Duration get keeps => const Duration(days: keepDays);

  @override
  String get clientIdLabel => tr('OAuth client ID');

  @override
  String get setupHint => tr('Google Drive is not set up in this build. To use it, create an OAuth client in the Google Cloud Console (project with the Drive API on, '
      'scope drive.file; type "Desktop app" on a computer, "Android" or "iOS" on a phone) and enter its client ID here; for a "Desktop app" '
      'client, add its secret after the ID, separated by a space.');

  // ---- the registration (the client id, and for a computer its secret)

  void _applyParts(String? id, String? secret) {
    final cleanId = id?.trim() ?? '';
    final effectiveId = cleanId.isEmpty ? defaultClientId : cleanId;
    final effectiveSecret = cleanId.isEmpty ? _defaultSecret : (secret?.trim() ?? '');
    oauth.clientId = effectiveId;
    oauth.tokenParams = effectiveSecret.isEmpty ? const {} : {'client_secret': effectiveSecret};
    oauth.redirectUri = _redirectUri();
  }

  /// What a phone returns to: Google reserves the scheme made of the client id, written backwards.
  String _redirectUri() {
    const suffix = '.apps.googleusercontent.com';
    final id = oauth.clientId;
    return id.endsWith(suffix) ? '${reverseScheme(id)}:/oauth2redirect' : 'notation://oauth/googledrive';
  }

  /// `123-abc.apps.googleusercontent.com` becomes `com.googleusercontent.apps.123-abc`.
  static String reverseScheme(String clientId) => 'com.googleusercontent.apps.${clientId.replaceFirst('.apps.googleusercontent.com', '')}';

  @override
  Future<void> loadClientId() async {
    final raw = (await settings?.get(settingsKey))?.trim();
    var secret = (await _clientSecretStore.read())?.trim();
    String? id;
    String? legacySecret;
    if (raw != null && raw.isNotEmpty) {
      if (raw.startsWith('{')) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            id = (decoded['id'] ?? decoded['clientId'] ?? decoded['client_id']) as String?;
            legacySecret = (decoded['secret'] ?? decoded['clientSecret'] ?? decoded['client_secret']) as String?;
          }
        } catch (_) {}
      } else {
        final parts = raw.split(RegExp(r'\s+'));
        id = parts.first;
        legacySecret = parts.length > 1 ? parts[1] : null;
      }
    }
    if (legacySecret != null && legacySecret.trim().isNotEmpty) {
      if (secret == null || secret.isEmpty) {
        secret = legacySecret.trim();
        await _clientSecretStore.write(secret);
      }
      if (id == null || id.trim().isEmpty) {
        await settings?.remove(settingsKey);
      } else {
        await settings?.set(settingsKey, id.trim());
      }
    }
    _applyParts(id, secret);
  }

  @override
  Future<void> setClientId(String id) async {
    final before = '${oauth.clientId} ${oauth.tokenParams['client_secret'] ?? ''}';
    final trimmed = id.trim();
    final parts = trimmed.isEmpty ? const <String>[] : trimmed.split(RegExp(r'\s+'));
    final nextId = parts.isEmpty ? '' : parts.first;
    final nextSecret = parts.length > 1 ? parts[1] : '';
    _applyParts(nextId, nextSecret);
    if ('${oauth.clientId} ${oauth.tokenParams['client_secret'] ?? ''}' != before) await oauth.disconnect();
    if (trimmed.isEmpty) {
      await settings?.remove(settingsKey);
      await _clientSecretStore.delete();
    } else {
      await settings?.set(settingsKey, nextId);
      if (nextSecret.isEmpty) {
        await _clientSecretStore.delete();
      } else {
        await _clientSecretStore.write(nextSecret);
      }
    }
    notifyListeners();
  }

  @override
  String get clientIdEntry {
    final secret = oauth.tokenParams['client_secret'];
    return secret == null || secret.isEmpty ? oauth.clientId : '${oauth.clientId} $secret';
  }

  @override
  bool get customClientId => oauth.clientId.isNotEmpty && (oauth.clientId != defaultClientId || (oauth.tokenParams['client_secret'] ?? '') != _defaultSecret);

  // ---- signing in and out

  @override
  Future<Uri> beginSignIn() async {
    if (!_loopback) {
      oauth.redirectUri = _redirectUri();
      return oauth.begin();
    }
    final listener = await _listen();
    oauth.redirectUri = 'http://127.0.0.1:${listener.port}';
    final page = await oauth.begin();
    unawaited(listener.redirect.then(_finish, onError: (Object e) {
      signInProblem = userMessage(e);
      debugPrint('[google_drive] sign-in redirect failed: $e');
      notifyListeners();
    }));
    return page;
  }

  Future<void> _finish(Uri uri) async {
    try {
      await oauth.finish(uri);
      signInProblem = null;
    } catch (e) {
      signInProblem = userMessage(e);
    }
    notifyListeners();
  }

  @override
  Future<bool> handleRedirect(Uri uri) async {
    final mine = oauth.clientId.isNotEmpty && uri.scheme == reverseScheme(oauth.clientId) && uri.path == '/oauth2redirect';
    if (!mine) return super.handleRedirect(uri);
    await _finish(uri);
    return true;
  }

  /// Signs out, and tells Google to void the sign-in (the refresh token, which every device of the person that took it over holds).
  @override
  Future<void> signOut() async {
    final token = oauth.refreshToken;
    await super.signOut();
    if (token == null) return;
    try {
      await _client.post<dynamic>(_revoke, data: {'token': token}, options: Options(contentType: Headers.formUrlEncodedContentType));
    } catch (_) {
      // (best effort: the person is signed out here either way, and can remove the app at myaccount.google.com/permissions)
    }
  }

  // ---- requests

  Dio? _made;
  Dio get _client => _dio ?? (_made ??= Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 2), sendTimeout: const Duration(minutes: 5), validateStatus: (s) => s != null && s < 500)));

  Map<String, Object?>? _json(Response<dynamic> r) {
    final d = r.data;
    if (d is Map) return d.cast<String, Object?>();
    if (d is List<int>) {
      try {
        final j = jsonDecode(utf8.decode(d, allowMalformed: true));
        if (j is Map) return j.cast<String, Object?>();
      } catch (_) {}
    }
    return null;
  }

  /// The reason Google gives for an error (`rateLimitExceeded`, `storageQuotaExceeded`, ...).
  String? _reason(Response<dynamic> r) {
    final error = _json(r)?['error'];
    final errors = error is Map ? error['errors'] : null;
    return errors is List && errors.isNotEmpty && errors.first is Map ? (errors.first as Map)['reason'] as String? : null;
  }

  static const _rateReasons = {'rateLimitExceeded', 'userRateLimitExceeded', 'backendError'};

  String errorText(Response<dynamic> r) {
    if (r.statusCode == 401) return tr('Google Drive did not accept the sign-in. Sign in again in the settings.');
    if (_reason(r) == 'storageQuotaExceeded') return tr('Your Google Drive is full.');
    return tr('Google Drive answered with an error ({code}).', {'code': r.statusCode});
  }

  /// One request, signed. A "no" because the access token ran out (401) is answered with a new token and one more try; "slow down"
  /// (429, 503, or 403 with a rate limit) waits for the time Google names in `Retry-After` (up to a minute) and tries again, three times.
  /// [body] makes the body anew for every try (a stream can be sent once).
  Future<Response<T>> call<T>(String method, String url, {Object? Function()? body, Map<String, String> headers = const {}, Map<String, Object?>? query, ResponseType? responseType, bool signed = true}) async {
    var renewed = false;
    for (var attempt = 0;; attempt++) {
      final Response<T> r;
      try {
        r = await _client.request<T>(
          url,
          data: body?.call(),
          queryParameters: query,
          options: Options(
            method: method,
            headers: {if (signed) 'Authorization': 'Bearer ${await oauth.accessToken()}', ...headers},
            responseType: responseType,
          ),
        );
      } on DioException catch (e) {
        // (a Dio that counts a 5xx as an error: it is an answer like the others here)
        final answer = e.response;
        if (e.type != DioExceptionType.badResponse || answer == null) rethrow;
        final slow = answer.statusCode == 503;
        if (slow && attempt < 3) {
          await _sleep(Duration(seconds: min(int.tryParse(answer.headers.value('retry-after') ?? '') ?? (1 << attempt), 60)));
          continue;
        }
        return answer as Response<T>;
      }
      final status = r.statusCode ?? 0;
      if (status == 401 && signed && !renewed) {
        renewed = true;
        await oauth.expireAccess();
        continue;
      }
      final slow = status == 429 || status == 503 || (status == 403 && _rateReasons.contains(_reason(r)));
      if (slow && attempt < 3) {
        final asked = int.tryParse(r.headers.value('retry-after') ?? '');
        await _sleep(Duration(seconds: min(asked ?? (1 << attempt), 60)));
        continue;
      }
      return r;
    }
  }

  static String _q(String s) => s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  // ---- folders and files by id

  final Map<String, String> _folderIds = {}; // the path below the app folder ('' is the app folder itself) -> id
  final Map<String, Future<String?>> _resolving = {};

  /// Forgets the ids that were found (a folder was removed in the Drive: they are looked for again).
  void forgetFolders() {
    _folderIds.clear();
    _resolving.clear();
  }

  /// Forgets the ids of the folder at [path] and of the folders below it (it was moved or removed: its name leads somewhere else now).
  void forgetFoldersUnder(String path) {
    _folderIds.removeWhere((k, _) => k == path || k.startsWith('$path/'));
    _resolving.clear();
  }

  /// Renames the file or folder [id] and/or moves it from the folder [oldParent] to [newParent] (a change in place: the content stays).
  Future<void> rename(String id, {required String name, String? oldParent, String? newParent}) async {
    final r = await call<dynamic>('PATCH', '$_api/drive/v3/files/$id',
        body: () => jsonEncode({'name': name}),
        headers: {'Content-Type': 'application/json'},
        query: {'fields': 'id', if (newParent != null && newParent != oldParent) ...{'addParents': newParent, 'removeParents': ?oldParent}, 'supportsAllDrives': true});
    if (r.statusCode != 200) throw CloudFolderException(errorText(r), r.statusCode);
  }

  static const _fileFields = 'id,name,createdTime,modifiedTime,md5Checksum,version,size';

  /// The oldest first: every device that sees the same duplicates picks the same one.
  static int _oldest(Map<String, Object?> a, Map<String, Object?> b) {
    final c = '${a['createdTime']}'.compareTo('${b['createdTime']}');
    return c != 0 ? c : '${a['id']}'.compareTo('${b['id']}');
  }

  /// The entries of folder [parent] named [name] (a folder or a file, as [folders] says), oldest first.
  Future<List<Map<String, Object?>>> findNamed(String parent, String name, {required bool folders}) async {
    final r = await call<dynamic>('GET', '$_api/drive/v3/files', query: {
      'q': "'${_q(parent)}' in parents and name = '${_q(name)}' and mimeType ${folders ? '=' : '!='} '$folderType' and trashed = false",
      'fields': 'files($_fileFields)',
      'pageSize': 100,
      'spaces': 'drive',
    });
    final data = _json(r);
    if (r.statusCode != 200 || data == null) throw CloudFolderException(errorText(r), r.statusCode);
    return [for (final e in (data['files'] as List? ?? const [])) if (e is Map) e.cast<String, Object?>()]..sort(_oldest);
  }

  /// The names (and more) of everything of one kind directly in the folder [parent], through all the pages.
  Future<List<Map<String, Object?>>> listChildren(String parent, {required bool folders}) async {
    final out = <Map<String, Object?>>[];
    String? page;
    do {
      final r = await call<dynamic>('GET', '$_api/drive/v3/files', query: {
        'q': "'${_q(parent)}' in parents and mimeType ${folders ? '=' : '!='} '$folderType' and trashed = false",
        'fields': 'nextPageToken,files(id,name,createdTime)',
        'pageSize': 1000,
        'spaces': 'drive',
        'pageToken': ?page,
      });
      final data = _json(r);
      if (r.statusCode != 200 || data == null) throw CloudFolderException(errorText(r), r.statusCode);
      for (final e in (data['files'] as List? ?? const [])) {
        if (e is Map) out.add(e.cast<String, Object?>());
      }
      page = data['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  /// The id of the folder at [path] below the app folder, made (with the ones on the way) when [create], else null when there is none.
  Future<String?> folderId(String path, {required bool create}) {
    final known = _folderIds[path];
    if (known != null) return Future.value(known);
    final key = '$create:$path';
    return _resolving[key] ??= _resolve(path, create).whenComplete(() {
      _resolving.remove(key); // (not returned: a future returned from here is waited for, and this one would wait for itself)
    });
  }

  Future<String?> _resolve(String path, bool create) async {
    final String parent;
    final String name;
    if (path.isEmpty) {
      parent = 'root';
      name = appFolder;
    } else {
      final slash = path.lastIndexOf('/');
      final up = await folderId(slash < 0 ? '' : path.substring(0, slash), create: create);
      if (up == null) return null;
      parent = up;
      name = slash < 0 ? path : path.substring(slash + 1);
    }
    var found = await findNamed(parent, name, folders: true);
    if (found.isEmpty) {
      if (!create) return null;
      final r = await call<dynamic>('POST', '$_api/drive/v3/files',
          query: {'fields': 'id'},
          body: () => jsonEncode({'name': name, 'mimeType': folderType, 'parents': [parent]}),
          headers: {'Content-Type': 'application/json'});
      final made = _json(r)?['id'] as String?;
      if (r.statusCode != 200 || made == null) throw CloudFolderException(errorText(r), r.statusCode);
      // another device may have made it at the same moment: look again, and let all of them take the oldest
      found = await findNamed(parent, name, folders: true);
      final winner = found.isEmpty ? made : '${found.first['id']}';
      if (winner != made) await remove(made);
      return _folderIds[path] = winner;
    }
    return _folderIds[path] = '${found.first['id']}';
  }

  /// Deletes the file or folder [id] (nothing when it is not there).
  Future<void> remove(String id) async {
    final r = await call<dynamic>('DELETE', '$_api/drive/v3/files/$id');
    if (r.statusCode != 204 && r.statusCode != 200 && r.statusCode != 404) throw CloudFolderException(errorText(r), r.statusCode);
  }

  /// Moves the file [id] to the Drive's bin (nothing when it is not there): what the library sync deletes can be brought back there for 30
  /// days, as at Dropbox and OneDrive, which keep deleted files too.
  Future<void> trash(String id) async {
    final r = await call<dynamic>('PATCH', '$_api/drive/v3/files/$id', body: () => jsonEncode({'trashed': true}), headers: {'Content-Type': 'application/json'}, query: {'fields': 'id'});
    if (r.statusCode != 200 && r.statusCode != 404) throw CloudFolderException(errorText(r), r.statusCode);
  }

  Future<Uint8List?> download(String id) async {
    final r = await call<List<int>>('GET', '$_api/drive/v3/files/$id', query: {'alt': 'media'}, responseType: ResponseType.bytes);
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200 || r.data == null) throw CloudFolderException(errorText(r), r.statusCode);
    return Uint8List.fromList(r.data!);
  }

  // ---- uploading

  /// Puts [bytes] in the file [fileId] (its content is replaced), or in a new file [name] in the folder [parent]; returns the id.
  Future<String> putContent({String? fileId, String? parent, String? name, required Uint8List bytes}) =>
      bytes.length <= multipartMax ? _multipart(fileId, parent, name, bytes) : _resumable(fileId, parent, name, bytes);

  Map<String, Object?> _meta(String? parent, String? name) => {'name': ?name, if (parent != null) 'parents': [parent]};

  String get _uploadHost => _api;

  Future<String> _multipart(String? fileId, String? parent, String? name, Uint8List bytes) async {
    final boundary = 'notation${Random.secure().nextInt(1 << 30)}x${bytes.length}';
    final head = utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${jsonEncode(_meta(fileId == null ? parent : null, name))}\r\n'
        '--$boundary\r\nContent-Type: application/octet-stream\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--');
    final payload = (BytesBuilder(copy: false)..add(head)..add(bytes)..add(tail)).takeBytes();

    final r = await call<dynamic>(fileId == null ? 'POST' : 'PATCH', '$_uploadHost/upload/drive/v3/files${fileId == null ? '' : '/$fileId'}',
        query: {'uploadType': 'multipart', 'fields': 'id'},
        body: () => Stream.fromIterable([payload]),
        headers: {'Content-Type': 'multipart/related; boundary=$boundary', 'Content-Length': '${payload.length}'});
    final id = _json(r)?['id'] as String?;
    if (r.statusCode != 200 || id == null) throw CloudFolderException(errorText(r), r.statusCode);
    return id;
  }

  Future<String> _resumable(String? fileId, String? parent, String? name, Uint8List bytes) async {
    final start = await call<dynamic>(fileId == null ? 'POST' : 'PATCH', '$_uploadHost/upload/drive/v3/files${fileId == null ? '' : '/$fileId'}',
        query: {'uploadType': 'resumable', 'fields': 'id'},
        body: () => jsonEncode(_meta(fileId == null ? parent : null, name)),
        headers: {'Content-Type': 'application/json; charset=UTF-8', 'X-Upload-Content-Type': 'application/octet-stream', 'X-Upload-Content-Length': '${bytes.length}'});
    final session = start.headers.value('location');
    if (start.statusCode != 200 || session == null) throw CloudFolderException(errorText(start), start.statusCode);
    final total = bytes.length;
    var at = 0, failures = 0;
    while (true) {
      final end = min(at + chunk, total);
      Response<dynamic>? r;
      try {
        r = await _client.put<dynamic>(
          session,
          data: Stream.fromIterable([Uint8List.sublistView(bytes, at, end)]),
          options: Options(followRedirects: false, headers: {'Content-Length': '${end - at}', 'Content-Range': 'bytes $at-${end - 1}/$total'}),
        );
      } on DioException catch (e) {
        if (e.response != null) {
          r = e.response;
        } else if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.receiveTimeout || e.type == DioExceptionType.sendTimeout) {
          r = null;
        } else {
          rethrow;
        }
      }
      final status = r?.statusCode ?? 0;
      if (status == 200 || status == 201) {
        final id = _json(r!)?['id'] as String?;
        if (id == null) throw CloudFolderException(errorText(r), status);
        return id;
      }
      if (status == 308) {
        at = _received(r!) ?? end;
        continue;
      }
      // a hiccup, "slow down", or a connection that dropped: ask the session how far it got, and go on from there
      final again = status == 0 || status == 429 || status >= 500;
      if (!again || ++failures > 5) throw CloudFolderException(r == null ? tr('Google Drive answered with an error ({code}).', {'code': 0}) : errorText(r), status == 0 ? 503 : status);
      final asked = int.tryParse(r?.headers.value('retry-after') ?? '');
      final baseMs = min(asked ?? (1 << failures), 60) * 1000;
      final delay = asked != null
          ? Duration(milliseconds: baseMs)
          : Duration(milliseconds: (baseMs ~/ 2) + Random().nextInt((baseMs - baseMs ~/ 2) + 1));
      await _sleep(delay);
      final probe = await _client.put<dynamic>(session, options: Options(followRedirects: false, headers: {'Content-Length': '0', 'Content-Range': 'bytes */$total'}));
      if (probe.statusCode == 200 || probe.statusCode == 201) {
        final id = _json(probe)?['id'] as String?;
        if (id != null) return id;
      }
      at = probe.statusCode == 308 ? (_received(probe) ?? 0) : at;
    }
  }

  /// How many bytes the session holds, from the `Range: bytes=0-N` of a 308 answer (none received: no header).
  int? _received(Response<dynamic> r) {
    final range = r.headers.value('range');
    final m = range == null ? null : RegExp(r'bytes=0-(\d+)').firstMatch(range);
    return m == null ? 0 : int.parse(m.group(1)!) + 1;
  }

  // ---- the sync through a folder

  /// A folder of the app folder for the sync of the library (see `FolderSync`).
  @override
  CloudFolder folderFor(String name) => _DriveFolder(this, name);

  // ---- sealed copies

  @override
  Future<StoredFile> store(Uint8List sealed) async {
    await _ledger.sweep(keeps + const Duration(hours: 1), (id) async {
      final r = await call<dynamic>('DELETE', '$_api/drive/v3/files/$id');
      return r.statusCode == 204 || r.statusCode == 200 || r.statusCode == 404;
    });
    final parent = await folderId('shared', create: true);
    final random = Random.secure();
    final name = '${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}.uninote.enc';
    final id = await putContent(parent: parent, name: name, bytes: sealed);
    await _ledger.add(id);
    final share = await call<dynamic>('POST', '$_api/drive/v3/files/$id/permissions',
        body: () => jsonEncode({'role': 'reader', 'type': 'anyone', 'allowFileDiscovery': false}), headers: {'Content-Type': 'application/json'});
    if (share.statusCode != 200) throw StateError(errorText(share));
    // `confirm=t` skips the page that Google puts in front of big files it could not scan
    return StoredFile(Uri.https('drive.usercontent.google.com', '/download', {'id': id, 'export': 'download', 'confirm': 't'}), id);
  }

  @override
  Future<void> replace(String ref, Uint8List sealed) async {
    await putContent(fileId: ref, bytes: sealed);
  }
}

/// The folder of the sync through a cloud folder: `Notation/<name>` in the person's Drive.
class _DriveFolder implements CloudFolder, BrowsableFolder {
  final GoogleDriveStorage _s;
  final String _name;

  _DriveFolder(this._s, this._name);

  @override
  String get label => 'Google Drive';

  /// Drive keeps no stamp for a folder that follows what is below it (its `modifiedTime` does not), so the sync is told nothing here and
  /// looks at the files, as it does for Dropbox and OneDrive.
  @override
  Future<Map<String, String>?> stamps(String dir) async => null;

  String _dir(String dir) => dir.isEmpty ? _name : '$_name/$dir';

  /// Runs [job]; when a folder it used is gone from the Drive (404) the remembered ids are dropped and it is run once more.
  Future<T> _again<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on CloudFolderException catch (e) {
      if (e.status != 404) rethrow;
      _s.forgetFolders();
      return job();
    }
  }

  @override
  Future<List<String>> subfolders(String path) => _again(() async {
        final id = await _s.folderId(path, create: false);
        if (id == null) return const <String>[];
        final names = {for (final e in await _s.listChildren(id, folders: true)) '${e['name']}'}.toList();
        return names..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      });

  @override
  Future<List<String>> list(String dir) => _again(() async {
        final id = await _s.folderId(_dir(dir), create: false);
        if (id == null) return const <String>[];
        return {for (final e in await _s.listChildren(id, folders: false)) '${e['name']}'}.toList();
      });

  (String, String) _split(String path) {
    final slash = path.lastIndexOf('/');
    return slash < 0 ? ('', path) : (path.substring(0, slash), path.substring(slash + 1));
  }

  @override
  Future<Uint8List?> read(String path) => _again(() async {
        final (dir, name) = _split(path);
        final parent = await _s.folderId(_dir(dir), create: false);
        if (parent == null) return null;
        final files = await _s.findNamed(parent, name, folders: false);
        if (files.isEmpty) return null;
        return _s.download('${files.first['id']}');
      });

  @override
  Future<void> write(String path, Uint8List bytes) => _again(() async {
        final (dir, name) = _split(path);
        final parent = (await _s.folderId(_dir(dir), create: true))!;
        final files = await _s.findNamed(parent, name, folders: false);
        if (files.isNotEmpty) {
          await _s.putContent(fileId: '${files.first['id']}', bytes: bytes);
          return;
        }
        final made = await _s.putContent(parent: parent, name: name, bytes: bytes);
        // made at the same moment on another device? Everybody keeps the oldest, and its content is this write
        final now = await _s.findNamed(parent, name, folders: false);
        if (now.isNotEmpty && '${now.first['id']}' != made) {
          await _s.remove(made);
          await _s.putContent(fileId: '${now.first['id']}', bytes: bytes);
        }
      });

  /// Changes the name and the parent of the file (or, when there is no file of that name, the folder: what is below it follows) in
  /// place. What is at the target (a file, or a folder when a folder moves) goes to the bin first.
  @override
  Future<void> move(String from, String to) => _again(() async {
        if (from == to) return;
        if (movesIntoItself(from, to)) throw ArgumentError('A path cannot be moved into itself or onto the directory that holds it: $from -> $to');
        final (fromDir, fromName) = _split(from);
        final (toDir, toName) = _split(to);
        final oldParent = await _s.folderId(_dir(fromDir), create: false);
        if (oldParent == null) return;
        var folder = false;
        var found = await _s.findNamed(oldParent, fromName, folders: false);
        if (found.isEmpty) {
          folder = true;
          found = await _s.findNamed(oldParent, fromName, folders: true);
        }
        if (found.isEmpty) return;
        final id = '${found.first['id']}';
        final newParent = (await _s.folderId(_dir(toDir), create: true))!;
        // The item is changed first and what was at the target goes to the bin after: Drive allows two of the same name, and a move that
        // fails halfway has not lost the target. (The oldest of equal names is read, so the old target stays "the" file until it is gone.)
        final replaced = await _s.findNamed(newParent, toName, folders: folder);
        await _s.rename(id, name: toName, oldParent: oldParent, newParent: newParent);
        for (final old in replaced) {
          if ('${old['id']}' != id) await _s.trash('${old['id']}');
        }
        if (folder) {
          _s.forgetFoldersUnder(_dir(from));
          _s.forgetFoldersUnder(_dir(to));
        }
      });

  @override
  Future<void> delete(String path) => _again(() async {
        final (dir, name) = _split(path);
        final parent = await _s.folderId(_dir(dir), create: false);
        if (parent == null) return;
        for (final f in await _s.findNamed(parent, name, folders: false)) {
          await _s.trash('${f['id']}');
        }
      });
}

class _DriveMemorySecret implements SecretStore {
  String? _value;
  @override
  Future<String?> read() async => _value;
  @override
  Future<void> write(String value) async => _value = value;
  @override
  Future<void> delete() async => _value = null;
}
