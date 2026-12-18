import '../util/user_message.dart';
import 'package:dio/dio.dart';

import '../l10n/language.dart';
import 'notation_server_account.dart';

/// One account as the admin API lists it (`GET /api/admin/users`). The detail form ([ServerUserDetail]) adds the files and devices.
class ServerUser {
  final String id, username, mode;
  final bool isAdmin, disabled;
  final int quotaBytes, usedBytes, createdAt, deviceCount;
  final int? lastSeen;

  const ServerUser({
    required this.id,
    required this.username,
    required this.mode,
    required this.isAdmin,
    required this.disabled,
    required this.quotaBytes,
    required this.usedBytes,
    required this.createdAt,
    required this.lastSeen,
    required this.deviceCount,
  });

  factory ServerUser.fromJson(Map<String, dynamic> j) => ServerUser(
        id: j['id'] as String? ?? '',
        username: j['username'] as String? ?? '',
        mode: j['mode'] as String? ?? 'blind',
        isAdmin: j['is_admin'] as bool? ?? false,
        disabled: j['disabled'] as bool? ?? false,
        quotaBytes: (j['quota_bytes'] as num?)?.toInt() ?? 0,
        usedBytes: (j['used_bytes'] as num?)?.toInt() ?? 0,
        createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
        lastSeen: (j['last_seen'] as num?)?.toInt(),
        deviceCount: (j['device_count'] as num?)?.toInt() ?? 0,
      );
}

/// A device of an account (the admin's view; [revokedAt] is set for one that was revoked).
class ServerAdminDevice {
  final String id, name;
  final int createdAt;
  final int? lastSeen, revokedAt;

  const ServerAdminDevice({required this.id, required this.name, required this.createdAt, this.lastSeen, this.revokedAt});

  bool get revoked => revokedAt != null;

  factory ServerAdminDevice.fromJson(Map<String, dynamic> j) => ServerAdminDevice(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
        lastSeen: (j['last_seen'] as num?)?.toInt(),
        revokedAt: (j['revoked_at'] as num?)?.toInt(),
      );
}

/// `GET /api/admin/users/{id}`: the account with its file count and devices.
class ServerUserDetail {
  final ServerUser user;
  final int fileCount;
  final List<ServerAdminDevice> devices;

  const ServerUserDetail(this.user, this.fileCount, this.devices);

  factory ServerUserDetail.fromJson(Map<String, dynamic> j) => ServerUserDetail(
        ServerUser.fromJson(j),
        (j['file_count'] as num?)?.toInt() ?? 0,
        [for (final d in (j['devices'] as List? ?? const []).cast<Map<String, dynamic>>()) ServerAdminDevice.fromJson(d)],
      );
}

class ServerInvite {
  final String id;
  final String? username, createdBy;
  final bool grantsAdmin, used;
  final int createdAt, expiresAt;
  final int? usedAt;

  const ServerInvite({
    required this.id,
    required this.username,
    required this.grantsAdmin,
    required this.createdAt,
    required this.expiresAt,
    required this.used,
    this.usedAt,
    this.createdBy,
  });

  bool expiredAt(DateTime now) => expiresAt * 1000 <= now.millisecondsSinceEpoch;

  factory ServerInvite.fromJson(Map<String, dynamic> j) => ServerInvite(
        id: j['id'] as String? ?? '',
        username: j['username'] as String?,
        grantsAdmin: j['grants_admin'] as bool? ?? false,
        createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
        expiresAt: (j['expires_at'] as num?)?.toInt() ?? 0,
        used: j['used'] as bool? ?? false,
        usedAt: (j['used_at'] as num?)?.toInt(),
        createdBy: j['created_by'] as String?,
      );
}

/// A new invite: [token] is what the person types when making the account. The server shows it only in this answer.
class ServerNewInvite {
  final String id, token;
  final String? username;
  final bool grantsAdmin;
  final int expiresAt;

  const ServerNewInvite({required this.id, required this.token, required this.username, required this.grantsAdmin, required this.expiresAt});
}

class ServerWorkerState {
  final String state;
  final bool usable, benched;
  final String? version, reason;

  const ServerWorkerState({required this.state, required this.usable, required this.benched, this.version, this.reason});
}

class ServerStats {
  final String version;
  final int uptimeSecs, users, totalBytes, liveRooms, syncRooms, transparentRooms;
  final ServerWorkerState worker;

  const ServerStats({
    required this.version,
    required this.uptimeSecs,
    required this.users,
    required this.totalBytes,
    required this.liveRooms,
    required this.syncRooms,
    required this.transparentRooms,
    required this.worker,
  });

  factory ServerStats.fromJson(Map<String, dynamic> j) {
    final w = (j['worker'] as Map?)?.cast<String, dynamic>() ?? const {};
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    return ServerStats(
      version: j['version'] as String? ?? '',
      uptimeSecs: n('uptime_secs'),
      users: n('users'),
      totalBytes: n('total_bytes'),
      liveRooms: n('live_rooms'),
      syncRooms: n('sync_rooms'),
      transparentRooms: n('transparent_rooms'),
      worker: ServerWorkerState(
        state: w['state'] as String? ?? 'not_configured',
        usable: w['usable'] as bool? ?? false,
        benched: w['benched'] as bool? ?? false,
        version: w['version'] as String?,
        reason: w['reason'] as String?,
      ),
    );
  }
}

/// `registration` is `invite` or `closed`.
class ServerAdminSettings {
  final String registration;
  final int defaultQuotaBytes;

  const ServerAdminSettings({required this.registration, required this.defaultQuotaBytes});

  factory ServerAdminSettings.fromJson(Map<String, dynamic> j) =>
      ServerAdminSettings(registration: j['registration'] as String? ?? 'invite', defaultQuotaBytes: (j['default_quota_bytes'] as num?)?.toInt() ?? 0);
}

class ServerAuditEntry {
  final String id, action;
  final int at;
  final String? actor, actorUsername, target, targetUsername;

  const ServerAuditEntry({required this.id, required this.at, required this.action, this.actor, this.actorUsername, this.target, this.targetUsername});

  factory ServerAuditEntry.fromJson(Map<String, dynamic> j) => ServerAuditEntry(
        id: '${j['id'] ?? ''}',
        at: (j['at'] as num?)?.toInt() ?? 0,
        action: j['action'] as String? ?? '',
        actor: j['actor'] as String?,
        actorUsername: j['actor_username'] as String?,
        target: j['target'] as String?,
        targetUsername: j['target_username'] as String?,
      );
}

/// What the screen needs of the admin API: a fake of this is what its tests use.
abstract class ServerAdminApi {
  Future<ServerStats> stats();
  Future<List<ServerUser>> users();
  Future<ServerUserDetail> user(String id);
  Future<ServerUserDetail> patchUser(String id, {int? quotaBytes, bool? disabled, bool? isAdmin});
  Future<void> revokeDevice(String userId, String deviceId);

  /// Deletes the account; [confirm] must be its user name (the server checks it too).
  Future<bool> deleteUser(String id, String confirm);
  Future<List<ServerInvite>> invites();
  Future<ServerNewInvite> createInvite({String? username, bool grantsAdmin = false, int? ttlDays});
  Future<void> deleteInvite(String id);
  Future<ServerAdminSettings> settings();
  Future<ServerAdminSettings> putSettings({String? registration, int? defaultQuotaBytes});
  Future<List<ServerAuditEntry>> audit({int limit = 100});
}

/// The admin API of a Notation Server (`/api/admin`, see the server's `docs/server/api.md`), with the device token of an admin account.
class NotationServerAdmin implements ServerAdminApi {
  final String address, token;
  final Dio? _dio;
  Dio? _made;

  NotationServerAdmin({required this.address, required this.token, Dio? dio}) : _dio = dio;

  Dio get _client => _dio ?? (_made ??= Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 60), sendTimeout: const Duration(seconds: 60))));

  Future<Map<String, dynamic>> _call(String method, String path, {Object? body, Map<String, Object?>? query}) async {
    final Response<dynamic> r;
    try {
      r = await _client.request<dynamic>(
        '$address/api/admin$path',
        data: body,
        queryParameters: query,
        options: Options(method: method, validateStatus: (_) => true, headers: {'Authorization': 'Bearer $token'}, responseType: ResponseType.json),
      );
    } on DioException catch (e) {
      throw ServerException(tr('Could not reach {host}: {error}', {'host': Uri.tryParse(address)?.host ?? address, 'error': explainError(e)}));
    }
    final s = r.statusCode ?? 0;
    if (s < 200 || s >= 300) throw adminFailure(s, r.data, retryAfter: r.headers.value('retry-after'));
    final d = r.data;
    return d is Map<String, dynamic> ? d : <String, dynamic>{};
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> j, String key) => (j[key] as List? ?? const []).cast<Map<String, dynamic>>();

  @override
  Future<ServerStats> stats() async => ServerStats.fromJson(await _call('GET', '/stats'));

  @override
  Future<List<ServerUser>> users() async => [for (final u in _list(await _call('GET', '/users'), 'users')) ServerUser.fromJson(u)];

  @override
  Future<ServerUserDetail> user(String id) async => ServerUserDetail.fromJson(await _call('GET', '/users/${Uri.encodeComponent(id)}'));

  @override
  Future<ServerUserDetail> patchUser(String id, {int? quotaBytes, bool? disabled, bool? isAdmin}) async => ServerUserDetail.fromJson(await _call('PATCH', '/users/${Uri.encodeComponent(id)}', body: {
        'quota_bytes': ?quotaBytes,
        'disabled': ?disabled,
        'is_admin': ?isAdmin,
      }));

  @override
  Future<void> revokeDevice(String userId, String deviceId) async {
    await _call('DELETE', '/users/${Uri.encodeComponent(userId)}/devices/${Uri.encodeComponent(deviceId)}');
  }

  @override
  Future<bool> deleteUser(String id, String confirm) async {
    final j = await _call('DELETE', '/users/${Uri.encodeComponent(id)}', query: {'confirm': confirm});
    return j['files_removed'] as bool? ?? true;
  }

  @override
  Future<List<ServerInvite>> invites() async => [for (final i in _list(await _call('GET', '/invites'), 'invites')) ServerInvite.fromJson(i)];

  @override
  Future<ServerNewInvite> createInvite({String? username, bool grantsAdmin = false, int? ttlDays}) async {
    final name = username == null ? '' : normalizeServerUsername(username);
    final j = await _call('POST', '/invites', body: {if (name.isNotEmpty) 'username': name, 'grants_admin': grantsAdmin, 'ttl_days': ?ttlDays});
    final token = j['invite'] as String?;
    if (token == null || token.isEmpty) throw ServerException(tr('The server answered with something this app does not understand.'));
    return ServerNewInvite(
      id: j['id'] as String? ?? '',
      token: token,
      username: j['username'] as String?,
      grantsAdmin: j['grants_admin'] as bool? ?? grantsAdmin,
      expiresAt: (j['expires_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<void> deleteInvite(String id) async {
    await _call('DELETE', '/invites/${Uri.encodeComponent(id)}');
  }

  @override
  Future<ServerAdminSettings> settings() async => ServerAdminSettings.fromJson(await _call('GET', '/settings'));

  @override
  Future<ServerAdminSettings> putSettings({String? registration, int? defaultQuotaBytes}) async => ServerAdminSettings.fromJson(
      await _call('PUT', '/settings', body: {'registration': ?registration, 'default_quota_bytes': ?defaultQuotaBytes}));

  @override
  Future<List<ServerAuditEntry>> audit({int limit = 100}) async =>
      [for (final e in _list(await _call('GET', '/audit', query: {'limit': limit}), 'entries')) ServerAuditEntry.fromJson(e)];

  /// Whether this token is an admin's: the stats answer, or 403 for an ordinary account. Null when that could not be told (offline, 5xx).
  Future<bool?> probe() async {
    try {
      await stats();
      return true;
    } on ServerException catch (e) {
      if (e.status == 403) return false;
      return null;
    }
  }
}

/// The words for an answer of the admin API that is no success; the codes of the admin API first, the general ones after.
ServerException adminFailure(int status, Object? body, {String? retryAfter}) {
  final code = body is Map ? body['error'] as String? : null;
  final words = switch ((status, code)) {
    (403, 'forbidden') => tr('This account is not an admin of the server.'),
    (400, 'confirm_required' || 'confirm_mismatch') => tr('The name typed does not match the account.'),
    (400, 'bad_quota') => tr('The space must be a number that is not negative.'),
    (400, 'bad_registration') => tr('Registration can be on invite or closed.'),
    (400, 'empty_patch') => tr('There is nothing to change.'),
    (404, _) => tr('The server does not know that any more. Refresh the list.'),
    (409, 'self_protected') => tr('You cannot do this to your own account.'),
    (409, 'last_admin') => tr('The server needs at least one admin that is switched on.'),
    (409, 'mode_fixed') => tr('The mode of an account cannot be changed. The person needs a new account.'),
    _ => null,
  };
  if (words != null) return ServerException(words, status, code);
  final e = serverFailure(status, body, retryAfter: retryAfter);
  return e is ServerException ? e : ServerException(e.message, status, code);
}
