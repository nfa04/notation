import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/nativeshare/native_share_provider.dart';
import 'package:notes/nativeshare/notation_server_shares.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

class _Adapter implements HttpClientAdapter {
  final List<RequestOptions> log = [];
  final Map<String, (int, Object?)> answers = {};

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    log.add(o);
    final a = answers['${o.method} ${o.uri.path}'] ?? (404, {'error': 'not_found', 'message': 'nothing here'});
    return ResponseBody.fromString(a.$2 == null ? '' : jsonEncode(a.$2), a.$1, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

const _id = '11111111-2222-3333-4444-555555555555';
const _share = {'id': _id, 'place': 'Notation Shares/Physics (Notation 3fa9c1)', 'owner': 'alice', 'grantee': {'id': 'u2', 'username': 'bob'}, 'role': 'write', 'accepted': false, 'created_at': 1};

void main() {
  late _Adapter ad;
  late NotationServerStorage storage;
  late NotationServerShares shares;

  Future<void> signIn(String mode) => storage.save('https://s.org', ServerSession(token: 'tok', username: 'alice', mode: mode, deviceId: 'd1', accountId: 'a1', isAdmin: false));

  setUp(() async {
    ad = _Adapter();
    storage = NotationServerStorage(null, secret: _Secret(), dio: Dio()..httpClientAdapter = ad);
    shares = NotationServerShares(storage);
    await signIn('transparent');
  });

  test('identity, availability and the reason for a blind account', () async {
    expect(shares.id, 'notation-server');
    expect(shares.label, 'Notation server');
    expect(shares.available, isTrue);
    expect(shares.unsupportedReason, isNull);
    await signIn('blind');
    expect(shares.unsupportedReason, contains('readable account'));
    await storage.remove();
    expect(shares.available, isFalse);
  });

  test('listed as usable only when signed in with a readable account (the rule of NativeShareService.usable and .unsupported)', () async {
    bool usable() => shares.available && shares.unsupportedReason == null;
    bool unsupported() => shares.available && shares.unsupportedReason != null;
    expect((usable(), unsupported()), (true, false));
    await signIn('blind');
    expect((usable(), unsupported()), (false, true));
    await storage.remove();
    expect((usable(), unsupported()), (false, false));
  });

  test('people: short queries make no request; results are read', () async {
    expect(await shares.searchPeople(' a '), isEmpty);
    expect(ad.log, isEmpty);
    ad.answers['GET /api/people'] = (200, {'people': [{'id': 'u2', 'username': 'bob'}]});
    final p = await shares.searchPeople('bo');
    expect(p.single.id, 'bob');
    expect(ad.log.single.queryParameters, {'q': 'bo'});
    expect(ad.log.single.headers['Authorization'], 'Bearer tok');
  });

  test('share, list, change role, unshare, remove folder', () async {
    ad.answers['POST /api/shares'] = (200, _share);
    final s = await shares.share('Notation Shares/Physics (Notation 3fa9c1)', const SharePerson('bob', 'bob'), ShareRole.editor);
    expect(s.id, _id);
    expect(s.role, ShareRole.editor);
    expect(jsonDecode(ad.log.last.data as String), {'place': 'Notation Shares/Physics (Notation 3fa9c1)', 'username': 'bob', 'role': 'write'});

    ad.answers['GET /api/shares'] = (200, {'shares': [_share]});
    final list = await shares.sharesOf('P');
    expect(list.single.person.id, 'bob');
    expect(ad.log.last.queryParameters, {'place': 'P'});

    ad.answers['PATCH /api/shares/$_id'] = (200, {..._share, 'role': 'read'});
    await shares.changeRole(s, ShareRole.viewer);
    expect(jsonDecode(ad.log.last.data as String), {'role': 'read'});

    ad.answers['DELETE /api/shares/$_id'] = (204, null);
    await shares.unshare(s);
    expect(ad.log.last.method, 'DELETE');

    ad.answers['DELETE /api/shares'] = (204, null);
    ad.answers['DELETE /api/store/file/P'] = (204, null);
    await shares.removeFolder('P');
    expect(ad.log.map((o) => '${o.method} ${o.uri.path}').toList().sublist(ad.log.length - 2), ['DELETE /api/shares', 'DELETE /api/store/file/P']);
  });

  test('incoming, accept and leave', () async {
    ad.answers['GET /api/shares/incoming'] = (200, {'shares': [{..._share, 'name': 'Physics (Notation 3fa9c1)'}]});
    final inc = await shares.incoming();
    expect(inc.single.pending, isTrue);
    expect(inc.single.place, '');
    expect(inc.single.owner, 'alice');
    expect(inc.single.name, 'Physics (Notation 3fa9c1)');
    ad.answers['POST /api/shares/$_id/accept'] = (200, {..._share, 'accepted': true});
    final acc = await shares.accept(inc.single);
    expect(acc.place, _id);
    expect(acc.role, ShareRole.editor);
    ad.answers['GET /api/shares/incoming'] = (200, {'shares': [{..._share, 'accepted': true, 'name': 'x'}]});
    expect((await shares.incoming()).single.place, _id);
    ad.answers['DELETE /api/shares/$_id'] = (204, null);
    await shares.leave(acc);
    expect(ad.log.last.uri.path, '/api/shares/$_id');
  });

  test('errors have plain words', () async {
    ad.answers['POST /api/shares'] = (409, {'error': 'mode_blind', 'message': 'x'});
    await expectLater(shares.share('P', const SharePerson('bob', 'bob'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('readable account'))));
    ad.answers['POST /api/shares'] = (404, {'error': 'no_such_person', 'message': 'x'});
    await expectLater(shares.share('P', const SharePerson('zed', 'zed'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('nobody'))));
    ad.answers['POST /api/shares'] = (400, {'error': 'self_share', 'message': 'x'});
    await expectLater(shares.share('P', const SharePerson('alice', 'alice'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('yourself'))));
    ad.answers['POST /api/shares'] = (401, {'error': 'unauthorized'});
    await expectLater(shares.share('P', const SharePerson('bob', 'bob'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('Sign in again'))));
  });

  test('folderAt: an own place uses /api/store, a share id uses /api/store/shared/<id> with paths relative to it', () async {
    ad.answers['GET /api/store/list'] = (200, {'entries': [{'name': 'a.txt'}]});
    ad.answers['GET /api/store/shared/$_id/list'] = (200, {'entries': [{'name': 'b.txt'}]});
    ad.answers['PUT /api/store/shared/$_id/file/dir/x'] = (200, null);
    expect(await shares.folderAt('Notation Shares/P (Notation 3fa9c1)').list('sub'), ['a.txt']);
    expect(ad.log.last.queryParameters, {'dir': 'Notation Shares/P (Notation 3fa9c1)/sub'});
    expect(await shares.folderAt(_id).list(''), ['b.txt']);
    expect(ad.log.last.queryParameters, {'dir': ''});
    await shares.folderAt(_id).write('dir/x', Uint8List.fromList([1]));
    expect(ad.log.last.uri.path, '/api/store/shared/$_id/file/dir/x');
  });
}
