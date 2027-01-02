import '../util/user_message.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:dio/dio.dart';

import '../cloudsync/cloud_folder.dart';
import '../l10n/language.dart';
import 'package:notation_content/util/apart.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'share_crypto.dart';

/// The account side of the Notation Server (see `docs/server/api.md` of the server and `docs/notation-server-sign-in.md` here): the check
/// of an address, sign-up with an invite, sign-in, the list of devices, and the keys that are made of the password.
///
/// The password never leaves the device. Argon2id makes 32 bytes of it; HKDF makes two independent keys of those: the `auth_key`, which is
/// what the server is sent (and checks), and the keybag key, which wraps the keybag (the secret of the profile) that the server stores and
/// can not open.

/// Argon2id cost. 64 MiB, 3 passes, 1 lane: what a phone can do in a few seconds without being killed for its memory.
class ServerKdf {
  /// Memory in KiB.
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  const ServerKdf({this.memoryKiB = 64 * 1024, this.iterations = 3, this.parallelism = 1});

  static const standard = ServerKdf();
}

/// The three keys of one password on one server.
class ServerKeys {
  /// The Argon2id output, kept only to make the test vectors; the two keys below are what is used.
  final Uint8List argon;

  /// Sent to the server as the proof of the password (base64url, no padding: [authKeyText]).
  final Uint8List authKey;

  /// Wraps the keybag; never sent.
  final Uint8List keybagKey;

  const ServerKeys(this.argon, this.authKey, this.keybagKey);

  String get authKeyText => b64u(authKey);
}

String b64u(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Uint8List unb64u(String text) => Uint8List.fromList(base64Url.decode(base64Url.normalize(text)));

const _hkdfAuthInfo = 'notation-server auth v1';
const _hkdfKeybagInfo = 'notation-server keybag v1';
const _saltLabel = 'notation-server salt v1';

/// How a typed address is written for the requests and for the salt: a scheme (`https://` when none was typed), the host in lower case,
/// the port when it is not the usual one, no closing slash. Null when it is no address, or `http` for a host that is not on this
/// machine (a password sent in the clear) and [allowInsecure] is off.
String? normalizeServerAddress(String typed, {bool allowInsecure = false}) {
  var t = typed.trim();
  if (t.isEmpty) return null;
  if (!t.contains('://')) t = 'https://$t';
  final u = Uri.tryParse(t);
  if (u == null || u.host.isEmpty || (u.scheme != 'https' && u.scheme != 'http')) return null;
  final local = u.host == 'localhost' || u.host == '127.0.0.1' || u.host == '[::1]' || u.host == '::1';
  if (u.scheme == 'http' && !local && !allowInsecure) return null;
  final defaultPort = u.scheme == 'https' ? 443 : 80;
  final port = u.hasPort && u.port != defaultPort ? ':${u.port}' : '';
  final host = u.host.contains(':') ? '[${u.host.toLowerCase()}]' : u.host.toLowerCase();
  final path = u.path.replaceAll(RegExp(r'/+$'), '');
  return '${u.scheme}://$host$port$path';
}

/// The user name as the server keeps it (it lower-cases).
String normalizeServerUsername(String typed) => typed.trim().toLowerCase();

/// The Argon2 salt: SHA-256 of `notation-server salt v1`, a newline, the normalised address, a newline and the normalised user name, so it
/// is known before the first request, differs per server and user, and nothing has to be stored.
Uint8List serverSalt(String address, String username) =>
    Uint8List.fromList(hash.sha256.convert(utf8.encode('$_saltLabel\n$address\n$username')).bytes);

/// The Argon2 salt of a server that names its own: SHA-256 of `notation-server salt v2`, a newline, the server's random `kdf_salt` (from
/// `/api/info`), a newline and the normalised user name. It does not depend on the address, so the same account opens from `localhost`,
/// a tunnel, a LAN address and a domain alike.
Uint8List serverSaltV2(String kdfSalt, String username) =>
    Uint8List.fromList(hash.sha256.convert(utf8.encode('notation-server salt v2\n$kdfSalt\n$username')).bytes);

/// The salt for [username]: from the server's own [kdfSalt] when it has one, otherwise (a server from before it had one) the address.
Uint8List _saltFor(String address, String username, String? kdfSalt) =>
    kdfSalt == null || kdfSalt.isEmpty ? serverSalt(address, username) : serverSaltV2(kdfSalt, username);

Future<ServerKeys> _deriveKeys(String password, Uint8List salt, ServerKdf kdf) async {
  final out = await Argon2id(memory: kdf.memoryKiB, parallelism: kdf.parallelism, iterations: kdf.iterations, hashLength: 32)
      .deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  final raw = Uint8List.fromList(await out.extractBytes());
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  Future<Uint8List> sub(String info) async =>
      Uint8List.fromList(await (await hkdf.deriveKey(secretKey: SecretKey(raw), nonce: const [], info: utf8.encode(info))).extractBytes());
  return ServerKeys(raw, await sub(_hkdfAuthInfo), await sub(_hkdfKeybagInfo));
}

/// Top level (and made of plain values only), so that the closure handed to the other isolate holds nothing of an object.
Future<List<Uint8List>> _deriveApart(String password, Uint8List salt, int memoryKiB, int iterations, int parallelism) => runApart(() async {
      final k = await _deriveKeys(password, salt, ServerKdf(memoryKiB: memoryKiB, iterations: iterations, parallelism: parallelism));
      return [k.argon, k.authKey, k.keybagKey];
    });

/// The keys of [password] for [username] on the server at [address] (both as typed: they are normalised here). Runs on another isolate.
Future<ServerKeys> deriveServerKeys(String password, String address, String username, {ServerKdf kdf = ServerKdf.standard, String? kdfSalt}) async {
  final a = normalizeServerAddress(address, allowInsecure: true) ?? address;
  final salt = _saltFor(a, normalizeServerUsername(username), kdfSalt);
  final r = await _deriveApart(password, salt, kdf.memoryKiB, kdf.iterations, kdf.parallelism);
  return ServerKeys(r[0], r[1], r[2]);
}

/// What the server stores for an account and can not read: a small JSON document with the secret of the profile (so a new device that
/// signs in gets it), sealed with the keybag key (XChaCha20-Poly1305 by [SecureBox]; nonce, cipher text, tag), the user name as the
/// associated data so that it opens only for that account. The secret of the profile is the one `cloud_sign_in.dart` keeps in the
/// recovery-key file; here the password takes the place of the recovery key.
class ServerKeybag {
  static const version = 1;

  static List<int> aad(String username) => utf8.encode('notation-server-keybag-v1|$username');

  static Uint8List plain(Uint8List? profileSecret) =>
      Uint8List.fromList(utf8.encode(jsonEncode({'v': version, if (profileSecret != null) 'profile_secret': b64u(profileSecret)})));

  static Future<Uint8List> seal(Uint8List keybagKey, String username, Uint8List? profileSecret) =>
      SecureBox(keybagKey).seal(plain(profileSecret), aad: aad(username));

  /// The profile secret in [sealed] (null when the keybag holds none or is empty), or throws if it does not open with this key.
  static Future<Uint8List?> open(Uint8List keybagKey, String username, Uint8List sealed) async {
    if (sealed.isEmpty) return null; // (an account made by the admin starts with an empty keybag)
    final bytes = await SecureBox(keybagKey).open(sealed, aad: aad(username));
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final s = json['profile_secret'] as String?;
    return s == null ? null : unb64u(s);
  }
}

/// `GET /api/info`.
class ServerInfo {
  final String name, version, registration;
  final List<String> features;
  final int maxFileBytes;

  /// The random salt of this server (null for a server from before it had one: the address is the salt then).
  final String? kdfSalt;

  const ServerInfo({required this.name, required this.version, required this.registration, required this.features, required this.maxFileBytes, this.kdfSalt});

  factory ServerInfo.fromJson(Map<String, dynamic> j) => ServerInfo(
        name: j['name'] as String? ?? '',
        version: j['version'] as String? ?? '',
        registration: j['registration'] as String? ?? '',
        features: [for (final f in (j['features'] as List? ?? const [])) '$f'],
        maxFileBytes: (j['max_file_bytes'] as num?)?.toInt() ?? 0,
        kdfSalt: j['kdf_salt'] as String?,
      );

  bool get isNotationServer => name == 'notation-server';

  /// Whether the server hosts the live sessions of readable (transparent) accounts itself.
  bool get hasTransparentRooms => features.contains('transparent_rooms');

  /// Whether the server hosts blind-mode sequencing relay rooms.
  bool get hasBlindRooms => features.contains('blind_rooms');

  /// Whether the server hosts any kind of live room.
  bool get hasAnyRooms => hasTransparentRooms || hasBlindRooms;
}

/// The answer to a sign-in or sign-up.
class ServerSession {
  final String token, deviceId, accountId, username, mode;
  final bool isAdmin;

  const ServerSession({required this.token, required this.deviceId, required this.accountId, required this.username, required this.mode, required this.isAdmin});

  factory ServerSession.fromJson(Map<String, dynamic> j) => ServerSession(
        token: j['device_token'] as String,
        deviceId: j['device_id'] as String? ?? '',
        accountId: j['account_id'] as String? ?? '',
        username: j['username'] as String? ?? '',
        mode: j['mode'] as String? ?? 'blind',
        isAdmin: j['is_admin'] as bool? ?? false,
      );
}

/// `GET /api/room-invite`: the session secret (when transparent or fallback) and room path of a note's live room.
class ServerRoomInvite {
  final String mode;
  final String path;
  final Uint8List? secret;

  /// Path of the WebSocket on the server, e.g. `/api/room/notes/a.uninote` or `/api/blind-room/...`.
  final String? roomPath;
  final bool fallback;
  final String? fallbackReason;

  const ServerRoomInvite({
    this.mode = 'transparent',
    required this.path,
    this.secret,
    this.roomPath,
    this.fallback = false,
    this.fallbackReason,
  });
}

/// A sign-in with what the keybag held.
class ServerLogin {
  final ServerSession session;

  /// The secret of the profile from the keybag, when it holds one.
  final Uint8List? profileSecret;

  const ServerLogin(this.session, this.profileSecret);
}

class ServerDevice {
  final String id, name;
  final int createdAt, lastSeen;
  final bool current;

  const ServerDevice({required this.id, required this.name, required this.createdAt, required this.lastSeen, required this.current});
}

/// A request the server refused or that did not make sense, with words for the person. [code] is the server's `error`.
class ServerException extends CloudFolderException {
  final String? code;

  const ServerException(super.message, [super.status, this.code]);
}

/// The words for an answer that is no success. 412 is a [CloudWriteConflict].
CloudFolderException serverFailure(int? status, Object? body, {String? retryAfter}) {
  String? code, said;
  if (body is Map) {
    code = body['error'] as String?;
    said = body['message'] as String?;
  } else if (body is List<int> && body.isNotEmpty) {
    try {
      final j = jsonDecode(utf8.decode(body, allowMalformed: true));
      if (j is Map) {
        code = j['error'] as String?;
        said = j['message'] as String?;
      }
    } catch (_) {}
  }
  final words = switch ((status, code)) {
    (412, _) => null,
    (401, 'invalid_credentials') => tr('The user name or password is not right.'),
    (401, _) => tr('This device is not signed in to the server (any more). Sign in again.'),
    (403, 'invalid_invite') => tr('The invite is not valid: it was used, has run out, or was made for another name.'),
    (403, _) => tr('The server does not allow this.'),
    (409, 'username_taken') => tr('That user name is taken.'),
    (409, _) => tr('A file and a folder have the same name on the server.'),
    (413, _) => tr('The file is too big for this server.'),
    (429, _) => retryAfter == null ? tr('The server is busy. Try again in a moment.') : tr('The server is busy. Try again in {n} seconds.', {'n': retryAfter}),
    (507, _) => tr('Your space on the server is full.'),
    (400, 'bad_username') => tr('The user name needs 3 to 32 characters: a-z, 0-9, dot, underscore, dash.'),
    (400, 'move_into_itself') => tr('A folder cannot be moved into itself.'),
    (final s?, _) when s >= 500 => tr('The server had a problem ({code}). Try again later.', {'code': status}),
    _ => said ?? tr('The server answered with an error ({code}).', {'code': status}),
  };
  if (status == 412) return const CloudWriteConflict();
  return ServerException(words!, status, code);
}

/// Talks to `/api/info`, `/api/auth/*`, `/api/keybag` and `/api/devices` of a server.
class NotationServerAccount {
  final Dio? _dio;
  final ServerKdf kdf;
  Dio? _made;

  /// [dio] is for tests (a fake server behind an adapter); [kdf] can be made cheap there.
  NotationServerAccount({Dio? dio, this.kdf = ServerKdf.standard}) : _dio = dio;

  Dio get _client =>
      _dio ?? (_made ??= Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 60), sendTimeout: const Duration(seconds: 60))));

  Future<Response<dynamic>> _call(String method, String address, String path, {Object? body, String? token, Map<String, Object?>? query}) =>
      _client.request<dynamic>(
        '$address/api$path',
        data: body,
        queryParameters: query,
        options: Options(method: method, validateStatus: (_) => true, headers: {if (token != null) 'Authorization': 'Bearer $token'}, responseType: ResponseType.json),
      );

  Map<String, dynamic> _ok(Response<dynamic> r) {
    final s = r.statusCode ?? 0;
    if (s < 200 || s >= 300) throw serverFailure(s, r.data, retryAfter: r.headers.value('retry-after'));
    final d = r.data;
    return d is Map<String, dynamic> ? d : <String, dynamic>{};
  }

  /// Whether there is a Notation Server at [address] and what it offers. Throws [CloudFolderException] (with words) when not.
  Future<ServerInfo> info(String address) async {
    final Response<dynamic> r;
    try {
      r = await _call('GET', address, '/info');
    } on DioException catch (e) {
      throw ServerException(tr('Could not reach {host}: {error}', {'host': Uri.tryParse(address)?.host ?? address, 'error': explainError(e)}));
    }
    final info = ServerInfo.fromJson(_ok(r));
    if (!info.isNotationServer) throw ServerException(tr('That is not a Notation Server.'));
    return info;
  }

  /// Makes an account. [invite] is the token of the invite link. [profileSecret] goes in the keybag, sealed, so that the other devices
  /// of the person get it by signing in.
  Future<ServerLogin> register({
    required String address,
    required String invite,
    required String username,
    required String password,
    required String mode,
    required String deviceName,
    Uint8List? profileSecret,
    Uint8List? sharePublicKey,
  }) async {
    final name = normalizeServerUsername(username);
    final keys = await deriveServerKeys(password, address, name, kdf: kdf, kdfSalt: (await info(address)).kdfSalt);
    final keybag = await ServerKeybag.seal(keys.keybagKey, name, profileSecret);
    final pubKey = sharePublicKey ?? (profileSecret != null && profileSecret.length == 32 ? await deriveAccountSharePublicKey(profileSecret) : null);
    final r = await _call('POST', address, '/auth/register', body: {
      'invite': invite.trim(),
      'username': name,
      'auth_key': keys.authKeyText,
      'mode': mode,
      'keybag': b64u(keybag),
      'device_name': deviceName,
      if (pubKey != null) 'share_public_key': b64u(pubKey),
    });
    return ServerLogin(ServerSession.fromJson(_ok(r)), profileSecret);
  }

  /// Signs in with a new device. The keybag is opened with the password's second key. A keybag that cannot be fetched or does not open
  /// FAILS the sign-in (the device would be in the account without the secret of the profile, and would later start a profile of its
  /// own): the token that was just made is revoked again. An empty keybag (an account made by the admin) is no failure: no secret yet.
  ///
  /// An empty keybag is filled with what [fillEmptyKeybag] gives (the secret of this device's profile), so that the devices that sign
  /// in after this one join the same profile; that secret is then the one returned.
  Future<ServerLogin> login({
    required String address,
    required String username,
    required String password,
    required String deviceName,
    Future<Uint8List?> Function()? fillEmptyKeybag,
  }) async {
    final name = normalizeServerUsername(username);
    final keys = await deriveServerKeys(password, address, name, kdf: kdf, kdfSalt: (await info(address)).kdfSalt);
    final r = await _call('POST', address, '/auth/login', body: {'username': name, 'auth_key': keys.authKeyText, 'device_name': deviceName});
    final session = ServerSession.fromJson(_ok(r));
    final owner = session.username.isEmpty ? name : session.username;
    Uint8List? secret;
    int? version;
    try {
      final k = _ok(await _call('GET', address, '/keybag', token: session.token));
      final text = k['keybag'] as String? ?? '';
      version = (k['version'] as num?)?.toInt();
      secret = await ServerKeybag.open(keys.keybagKey, owner, unb64u(text));
    } catch (_) {
      try {
        await logout(address, session.token);
      } catch (_) {
        // (the token stays valid until it is revoked from another device)
      }
      throw ServerException(tr('Signed in, but the keys of your profile could not be opened. Nothing was changed on this device. Try again, or ask the admin.'));
    }
    if (secret == null && fillEmptyKeybag != null && version != null) {
      final mine = await fillEmptyKeybag();
      if (mine != null) {
        final put = await _call('PUT', address, '/keybag', token: session.token, body: {'keybag': b64u(await ServerKeybag.seal(keys.keybagKey, owner, mine)), 'base_version': version});
        final s = put.statusCode ?? 0;
        // (412: another device filled it meanwhile; that one stays, and signing in again takes it over)
        if (s >= 200 && s < 300) secret = mine;
      }
    }
    return ServerLogin(session, secret);
  }

  /// What a device of the owner (or an accepted write grantee when [shareId] is given) needs to join the live room of the note at [path].
  Future<ServerRoomInvite> roomInvite(
    String address,
    String token,
    String path, {
    int editFormat = 1,
    String? shareId,
    bool blindOnly = false,
  }) async {
    final query = <String, Object?>{
      'path': path,
      'edit_format': '$editFormat',
      if (shareId != null && shareId.isNotEmpty) 'share': shareId,
      if (blindOnly) 'mode': 'blind',
    };
    final j = _ok(await _call('GET', address, '/room-invite', token: token, query: query));
    final mode = j['mode'] as String? ?? 'transparent';
    final rawSecret = j['secret'] as String?;
    Uint8List? secret;
    if (rawSecret != null && rawSecret.isNotEmpty) {
      secret = unb64u(rawSecret);
      if (secret.length != 32) throw ServerException(tr('The server answered with something this app does not understand.'));
    } else if (mode != 'blind') {
      throw ServerException(tr('The server answered with something this app does not understand.'));
    }
    return ServerRoomInvite(
      mode: mode,
      path: j['path'] as String? ?? path,
      secret: secret,
      roomPath: j['room_path'] as String?,
      fallback: j['fallback'] == true,
      fallbackReason: j['fallback_reason'] as String?,
    );
  }

  /// Revokes the token of this device.
  Future<void> logout(String address, String token) async {
    final r = await _call('POST', address, '/auth/logout', token: token);
    final s = r.statusCode ?? 0;
    if (s == 401) return; // (already gone)
    _ok(r);
  }

  Future<List<ServerDevice>> devices(String address, String token) async {
    final j = _ok(await _call('GET', address, '/devices', token: token));
    return [
      for (final d in (j['devices'] as List? ?? const []).cast<Map<String, dynamic>>())
        ServerDevice(
          id: d['id'] as String,
          name: d['name'] as String? ?? '',
          createdAt: (d['created_at'] as num?)?.toInt() ?? 0,
          lastSeen: (d['last_seen'] as num?)?.toInt() ?? 0,
          current: d['current'] as bool? ?? false,
        ),
    ];
  }

  Future<void> revokeDevice(String address, String token, String id) async {
    final r = await _call('DELETE', address, '/devices/${Uri.encodeComponent(id)}', token: token);
    if (r.statusCode == 404) return;
    _ok(r);
  }
}
