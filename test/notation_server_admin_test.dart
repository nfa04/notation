import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_account.dart' show ServerException;
import 'package:notes/collab/notation_server_admin.dart';

class _Adapter implements HttpClientAdapter {
  final List<RequestOptions> log = [];
  final Map<String, (int, Object?)> answers = {};

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    log.add(o);
    final a = answers['${o.method} ${o.uri.path}'] ?? (404, {'error': 'not_found', 'message': 'x'});
    return ResponseBody.fromString(a.$2 == null ? '' : jsonEncode(a.$2), a.$1, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

const _user = {'id': 'u1', 'username': 'alice', 'mode': 'blind', 'is_admin': false, 'disabled': false, 'quota_bytes': 100, 'used_bytes': 5, 'created_at': 10, 'last_seen': null, 'device_count': 2};

void main() {
  late _Adapter ad;
  late NotationServerAdmin admin;
  setUp(() {
    ad = _Adapter();
    admin = NotationServerAdmin(address: 'https://s.org', token: 'tok', dio: Dio()..httpClientAdapter = ad);
  });

  test('users, detail and patch use the token and read the fields', () async {
    ad.answers['GET /api/admin/users'] = (200, {'users': [_user]});
    ad.answers['GET /api/admin/users/u1'] = (200, {..._user, 'file_count': 3, 'devices': [{'id': 'd1', 'name': 'Pixel', 'created_at': 1, 'last_seen': 2, 'revoked_at': null}, {'id': 'd2', 'name': 'Old', 'created_at': 1, 'revoked_at': 9}]});
    ad.answers['PATCH /api/admin/users/u1'] = (200, {..._user, 'disabled': true, 'file_count': 3, 'devices': []});
    final users = await admin.users();
    expect(users.single.username, 'alice');
    expect(users.single.lastSeen, isNull);
    expect(ad.log.last.headers['Authorization'], 'Bearer tok');
    final d = await admin.user('u1');
    expect(d.fileCount, 3);
    expect(d.devices.map((e) => e.revoked), [false, true]);
    final p = await admin.patchUser('u1', disabled: true);
    expect(p.user.disabled, isTrue);
    expect(ad.log.last.data, {'disabled': true});
  });

  test('deleting an account sends the typed name', () async {
    ad.answers['DELETE /api/admin/users/u1'] = (200, {'deleted': true, 'files_removed': false});
    expect(await admin.deleteUser('u1', 'alice'), isFalse);
    expect(ad.log.last.queryParameters, {'confirm': 'alice'});
  });

  test('a device is revoked and a 204 is fine', () async {
    ad.answers['DELETE /api/admin/users/u1/devices/d1'] = (204, null);
    await admin.revokeDevice('u1', 'd1');
    expect(ad.log.last.method, 'DELETE');
  });

  test('an invite is made with the name lower-cased and its code is returned', () async {
    ad.answers['POST /api/admin/invites'] = (201, {'id': 'i1', 'invite': 'secret', 'username': 'bob', 'grants_admin': true, 'expires_at': 5});
    final made = await admin.createInvite(username: ' Bob ', grantsAdmin: true, ttlDays: 3);
    expect(made.token, 'secret');
    expect(ad.log.last.data, {'username': 'bob', 'grants_admin': true, 'ttl_days': 3});
    ad.answers['GET /api/admin/invites'] = (200, {'invites': [{'id': 'i1', 'username': null, 'grants_admin': false, 'created_at': 1, 'expires_at': 2, 'used': true, 'used_at': 2, 'created_by': 'x'}]});
    final list = await admin.invites();
    expect(list.single.used, isTrue);
    expect(list.single.username, isNull);
  });

  test('stats, settings and audit are read', () async {
    ad.answers['GET /api/admin/stats'] = (200, {'version': '1', 'uptime_secs': 60, 'users': 2, 'total_bytes': 9, 'live_rooms': 1, 'sync_rooms': 2, 'transparent_rooms': 0, 'worker': {'state': 'ready', 'usable': true, 'benched': false, 'version': '0.1', 'reason': null}});
    ad.answers['GET /api/admin/settings'] = (200, {'registration': 'closed', 'default_quota_bytes': 7});
    ad.answers['PUT /api/admin/settings'] = (200, {'registration': 'invite', 'default_quota_bytes': 7});
    ad.answers['GET /api/admin/audit'] = (200, {'entries': [{'id': 1, 'at': 5, 'actor': null, 'actor_username': null, 'action': 'user.delete', 'target': 'u', 'target_username': null}]});
    expect((await admin.stats()).worker.state, 'ready');
    expect((await admin.settings()).registration, 'closed');
    expect((await admin.putSettings(registration: 'invite')).registration, 'invite');
    expect(ad.log.last.data, {'registration': 'invite'});
    final a = await admin.audit(limit: 5);
    expect(a.single.action, 'user.delete');
    expect(ad.log.last.queryParameters, {'limit': 5});
  });

  test('errors become words with the status and code', () async {
    ad.answers['GET /api/admin/users'] = (403, {'error': 'forbidden', 'message': 'no'});
    ad.answers['DELETE /api/admin/users/u1'] = (400, {'error': 'confirm_mismatch', 'message': 'no'});
    ad.answers['PATCH /api/admin/users/u2'] = (409, {'error': 'last_admin', 'message': 'no'});
    await expectLater(admin.users(), throwsA(isA<ServerException>().having((e) => e.status, 'status', 403).having((e) => e.code, 'code', 'forbidden')));
    await expectLater(admin.deleteUser('u1', 'x'), throwsA(isA<ServerException>().having((e) => e.code, 'code', 'confirm_mismatch')));
    await expectLater(admin.patchUser('u2', isAdmin: false), throwsA(isA<ServerException>().having((e) => e.message, 'message', contains('at least one admin'))));
  });

  test('probe tells admin, not admin, and unknown', () async {
    ad.answers['GET /api/admin/stats'] = (200, {'worker': {}});
    expect(await admin.probe(), isTrue);
    ad.answers['GET /api/admin/stats'] = (403, {'error': 'forbidden', 'message': 'no'});
    expect(await admin.probe(), isFalse);
    ad.answers['GET /api/admin/stats'] = (503, {'error': 'x', 'message': 'no'});
    expect(await admin.probe(), isNull);
  });
}
