import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/collab/share_crypto.dart';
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

  test('identity, availability, and sealsShares for transparent vs blind accounts', () async {
    expect(shares.id, 'notation-server');
    expect(shares.label, 'Notation server');
    expect(shares.available, isTrue);
    expect(shares.unsupportedReason, isNull);
    expect(shares.sealsShares, isFalse);
    await signIn('blind');
    expect(shares.unsupportedReason, isNull);
    expect(shares.sealsShares, isTrue);
    await storage.remove();
    expect(shares.available, isFalse);
  });

  test('listed as usable when signed in for both transparent and blind accounts', () async {
    bool usable() => shares.available && shares.unsupportedReason == null;
    bool unsupported() => shares.available && shares.unsupportedReason != null;
    expect((usable(), unsupported()), (true, false));
    await signIn('blind');
    expect((usable(), unsupported()), (true, false));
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
    ad.answers['POST /api/shares'] = (400, {'error': 'wrapped_key_required', 'message': 'x'});
    await expectLater(
      shares.share('P', const SharePerson('bob', 'bob'), ShareRole.viewer),
      throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('encryption key'))),
    );
    ad.answers['POST /api/shares'] = (400, {'error': 'bad_wrapped_key', 'message': 'x'});
    await expectLater(
      shares.share('P', const SharePerson('bob', 'bob'), ShareRole.viewer),
      throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('unexpected format'))),
    );
    ad.answers['POST /api/shares'] = (404, {'error': 'no_such_person', 'message': 'x'});
    await expectLater(shares.share('P', const SharePerson('zed', 'zed'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('nobody'))));
    ad.answers['POST /api/shares'] = (400, {'error': 'self_share', 'message': 'x'});
    await expectLater(shares.share('P', const SharePerson('alice', 'alice'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('yourself'))));
    ad.answers['POST /api/shares'] = (401, {'error': 'unauthorized'});
    await expectLater(shares.share('P', const SharePerson('bob', 'bob'), ShareRole.viewer), throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('Sign in again'))));
  });

  test('sealed share key publish, wrapped_key creation, incoming, and unwrapShareKey round-trip', () async {
    final aliceSecret = Uint8List.fromList(List.generate(32, (i) => i + 1));
    final bobSecret = Uint8List.fromList(List.generate(32, (i) => i + 40));
    final bobPub = await deriveAccountSharePublicKey(bobSecret);

    final aliceShares = NotationServerShares(storage, profileSecret: () async => aliceSecret);
    await signIn('blind');

    // ensureShareKeyPublished sends PUT /api/account/share-key once per session+key.
    ad.answers['PUT /api/account/share-key'] = (204, null);
    await aliceShares.ensureShareKeyPublished();
    await aliceShares.ensureShareKeyPublished();
    expect(ad.log.where((r) => r.method == 'PUT' && r.uri.path == '/api/account/share-key').length, 1);

    // searchPeople decodes share_public_key.
    ad.answers['GET /api/people'] = (200, {
      'people': [
        {'id': 'u2', 'username': 'bob', 'share_public_key': b64u(bobPub)},
      ],
    });
    final people = await aliceShares.searchPeople('bo');
    expect(people.single.publicKey, equals(bobPub));

    // Sharing in blind mode wraps shareKey into wrapped_key (using fallback lookup when publicKey missing).
    final shareKey = randomShareKey();
    ad.answers['GET /api/people/bob/share-key'] = (200, {'id': 'u2', 'username': 'bob', 'share_public_key': b64u(bobPub)});
    ad.answers['POST /api/shares'] = (200, {..._share, 'sealed': true});
    await aliceShares.share('Notation Shares/Secret', const SharePerson('bob', 'bob'), ShareRole.editor, shareKey: shareKey);
    final postBody = jsonDecode(ad.log.last.data as String) as Map;
    final wrappedB64 = postBody['wrapped_key'] as String?;
    expect(wrappedB64, isNotNull);
    expect(unb64u(wrappedB64!).length, 104);

    // Missing recipient public key gives a friendly message.
    ad.answers['GET /api/people/carol/share-key'] = (404, {'error': 'not_found', 'message': 'not found'});
    await expectLater(
      aliceShares.share('Notation Shares/Secret', const SharePerson('carol', 'carol'), ShareRole.editor, shareKey: shareKey),
      throwsA(isA<NativeShareException>().having((e) => e.message, 'm', contains('open the app once'))),
    );

    // Bob's account receives the sealed share and unwraps the shareKey.
    final bobStorage = NotationServerStorage(null, secret: _Secret(), dio: Dio()..httpClientAdapter = ad);
    await bobStorage.save('https://s.org', ServerSession(token: 'tok-bob', username: 'bob', mode: 'blind', deviceId: 'd2', accountId: 'u2', isAdmin: false));
    final bobShares = NotationServerShares(bobStorage, profileSecret: () async => bobSecret);
    ad.answers['GET /api/shares/incoming'] = (200, {
      'shares': [
        {..._share, 'name': 'Secret', 'sealed': true, 'wrapped_key': wrappedB64},
      ],
    });
    final inc = await bobShares.incoming();
    expect(inc.single.sealed, isTrue);
    expect(inc.single.wrappedKey, wrappedB64);

    ad.answers['POST /api/shares/$_id/accept'] = (200, {..._share, 'accepted': true, 'sealed': true, 'wrapped_key': wrappedB64});
    final acc = await bobShares.accept(inc.single);
    final unwrapped = await bobShares.unwrapShareKey(acc);
    expect(unwrapped, equals(shareKey));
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
