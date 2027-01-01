import '../util/user_message.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../cloudsync/cloud_folder.dart';
import '../collab/notation_server_account.dart';
import '../collab/notation_server_storage.dart';
import '../collab/share_crypto.dart' as share_crypto;
import '../l10n/language.dart';
import 'native_share_provider.dart';

/// Sharing a folder with the other accounts of the same Notation Server (`/api/people`, `/api/shares`). The files of a share are the
/// files of the owner, read and written through `/api/store/shared/<id>` by the person it is shared with; the owner keeps using the
/// plain `/api/store` paths. The quota of the files is the owner's. Sealed (blind) accounts share with a per-share key wrapped to the
/// recipient's X25519 share public key (`wrapped_key`).
class NotationServerShares extends NativeShareProvider {
  final NotationServerStorage _storage;
  final Future<Uint8List?> Function()? _profileSecret;
  String? _publishedFor;

  NotationServerShares(this._storage, {Future<Uint8List?> Function()? profileSecret}) : _profileSecret = profileSecret;

  @override
  String get id => 'notation-server';

  @override
  String get label => tr('Notation server');

  @override
  CloudCapabilities get capabilities => NotationServerStorage.capabilities;

  @override
  bool get available => _storage.available;

  @override
  bool get sealsShares => _storage.mode == 'blind';

  @override
  String? get unsupportedReason => null;

  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  /// Whether [place] is a share given to this account (its id) and not a folder of its own.
  static bool isIncomingPlace(String place) => _uuid.hasMatch(place);

  Future<dynamic> _call(String method, String path, {Object? body, Map<String, Object?>? query, Set<int> ok = const {200, 201}}) async {
    final a = _storage.address, t = _storage.token;
    if (a == null || t == null) throw NativeShareException(_storage.unavailableReason);
    final Response<List<int>> r;
    try {
      r = await _storage.http.request<List<int>>(
        '$a/api$path',
        data: body == null ? null : jsonEncode(body),
        queryParameters: query,
        options: Options(
          method: method,
          responseType: ResponseType.bytes,
          validateStatus: (_) => true,
          headers: {'Authorization': 'Bearer $t', if (body != null) 'Content-Type': 'application/json'},
        ),
      );
    } on DioException catch (e) {
      throw NativeShareException(tr('Could not reach the Notation server: {error}', {'error': explainError(e)}));
    }
    final status = r.statusCode ?? 0;
    if (!ok.contains(status)) throw _fail(status, r.data, r.headers.value('retry-after'));
    final bytes = r.data;
    if (bytes == null || bytes.isEmpty) return null;
    return jsonDecode(utf8.decode(bytes));
  }

  NativeShareException _fail(int status, List<int>? body, String? retryAfter) {
    String? code;
    try {
      final j = body == null || body.isEmpty ? null : jsonDecode(utf8.decode(body, allowMalformed: true));
      if (j is Map) code = j['error'] as String?;
    } catch (_) {}
    final words = switch ((status, code)) {
      (400, 'wrapped_key_required') => tr('A sealed account must include an encryption key when sharing.'),
      (400, 'bad_wrapped_key') => tr('The shared encryption key has an unexpected format.'),
      (400, 'bad_share_key') => tr('Your share public key has an unexpected format.'),
      (404, 'no_such_person') => tr('There is nobody with that name on this server.'),
      (400, 'self_share') => tr('You cannot share with yourself.'),
      (400, 'short_query') => tr('Type at least two letters to search for a person.'),
      _ => serverFailure(status, body, retryAfter: retryAfter).message,
    };
    return NativeShareException(words);
  }

  static ShareRole _role(Object? r) => r == 'write' ? ShareRole.editor : ShareRole.viewer;

  static ProviderShare _share(Map<dynamic, dynamic> j) {
    final g = (j['grantee'] as Map?) ?? const {};
    final name = '${g['username'] ?? ''}';
    return ProviderShare('${j['id']}', SharePerson(name, name), _role(j['role']));
  }

  /// Publishes this account's X25519 share public key to the server once per signed-in session and key.
  Future<void> ensureShareKeyPublished() async {
    if (!_storage.available) return;
    final secret = await _profileSecret?.call();
    if (secret == null || secret.length != 32) return;
    final pub = await share_crypto.deriveAccountSharePublicKey(secret);
    final pubText = b64u(pub);
    final tag = '${_storage.address}|${_storage.username}|$pubText';
    if (_publishedFor == tag) return;
    await _call('PUT', '/account/share-key', body: {'share_public_key': pubText}, ok: const {200, 204});
    _publishedFor = tag;
  }

  static Uint8List? _decodePublicKey(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final bytes = unb64u(raw);
      return bytes.length == 32 ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _recipientPublicKey(SharePerson person) async {
    final cached = person.publicKey;
    if (cached != null && cached.length == 32) return cached;
    final a = _storage.address, t = _storage.token;
    if (a == null || t == null) throw NativeShareException(_storage.unavailableReason);
    final Response<List<int>> r;
    try {
      r = await _storage.http.request<List<int>>(
        '$a/api/people/${Uri.encodeComponent(person.id)}/share-key',
        options: Options(
          method: 'GET',
          responseType: ResponseType.bytes,
          validateStatus: (_) => true,
          headers: {'Authorization': 'Bearer $t'},
        ),
      );
    } on DioException catch (e) {
      throw NativeShareException(tr('Could not reach the Notation server: {error}', {'error': explainError(e)}));
    }
    final status = r.statusCode ?? 0;
    if (status == 404) {
      String? code;
      try {
        final j = r.data == null || r.data!.isEmpty ? null : jsonDecode(utf8.decode(r.data!, allowMalformed: true));
        if (j is Map) code = j['error'] as String?;
      } catch (_) {}
      if (code == 'no_such_person') {
        throw NativeShareException(tr('There is nobody with that name on this server.'));
      }
      throw NativeShareException(tr('This person needs to open the app once before they can receive a sealed share.'));
    }
    if (status < 200 || status >= 300) {
      throw _fail(status, r.data, r.headers.value('retry-after'));
    }
    final j = r.data == null || r.data!.isEmpty ? null : jsonDecode(utf8.decode(r.data!));
    final pk = j is Map ? _decodePublicKey(j['share_public_key']) : null;
    if (pk == null) {
      throw NativeShareException(tr('This person needs to open the app once before they can receive a sealed share.'));
    }
    return pk;
  }

  @override
  Future<List<SharePerson>> searchPeople(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    final j = await _call('GET', '/people', query: {'q': q});
    return [
      for (final p in ((j as Map?)?['people'] as List? ?? const []).whereType<Map>())
        SharePerson('${p['username']}', '${p['username']}', publicKey: _decodePublicKey(p['share_public_key'])),
    ];
  }

  @override
  Future<ProviderShare> share(String place, SharePerson person, ShareRole role, {Uint8List? shareKey}) async {
    final body = <String, Object?>{'place': place, 'username': person.id, 'role': role.id};
    if (sealsShares || shareKey != null) {
      if (shareKey == null || shareKey.length != 32) {
        throw NativeShareException(tr('The encryption key for this sealed share is missing.'));
      }
      try {
        await ensureShareKeyPublished();
      } catch (e) {
        debugPrint('[shares] could not publish share public key before sharing: $e');
        if (e is NativeShareException) rethrow;
      }
      final pub = await _recipientPublicKey(person);
      final wrapped = await share_crypto.wrapShareKey(pub, shareKey);
      body['wrapped_key'] = b64u(wrapped);
    }
    final j = await _call('POST', '/shares', body: body);
    return _share(j as Map);
  }

  @override
  Future<List<ProviderShare>> sharesOf(String place) async {
    final j = await _call('GET', '/shares', query: {'place': place});
    return [for (final s in ((j as Map?)?['shares'] as List? ?? const []).whereType<Map>()) _share(s)];
  }

  @override
  Future<void> changeRole(ProviderShare share, ShareRole role) async {
    await _call('PATCH', '/shares/${Uri.encodeComponent(share.id)}', body: {'role': role.id});
  }

  @override
  Future<void> unshare(ProviderShare share) async {
    await _call('DELETE', '/shares/${Uri.encodeComponent(share.id)}', ok: const {200, 204, 404});
  }

  @override
  Future<void> removeFolder(String place) async {
    await _call('DELETE', '/shares', query: {'place': place}, ok: const {200, 204, 404});
    try {
      await folderAt(place).delete('');
    } on CloudFolderException catch (e) {
      if (e.status != 404) rethrow; // (gone already)
    }
  }

  @override
  Future<List<IncomingShare>> incoming() async {
    try {
      await ensureShareKeyPublished();
    } catch (e) {
      debugPrint('[shares] could not publish share public key before listing incoming shares: $e');
    }
    final j = await _call('GET', '/shares/incoming');
    return [
      for (final s in ((j as Map?)?['shares'] as List? ?? const []).whereType<Map>())
        IncomingShare(
          id: '${s['id']}',
          name: '${s['name'] ?? s['place'] ?? ''}'.split('/').last,
          owner: '${s['owner'] ?? ''}',
          role: _role(s['role']),
          pending: s['accepted'] != true,
          place: s['accepted'] == true ? '${s['id']}' : '',
          wrappedKey: s['wrapped_key'] as String?,
          sealed: s['sealed'] == true,
        ),
    ];
  }

  @override
  Future<IncomingShare> accept(IncomingShare share) async {
    if (!share.pending) return share;
    final j = await _call('POST', '/shares/${Uri.encodeComponent(share.id)}/accept') as Map;
    return IncomingShare(
      id: share.id,
      name: share.name,
      owner: share.owner,
      role: _role(j['role']),
      place: '${j['id'] ?? share.id}',
      wrappedKey: j['wrapped_key'] as String? ?? share.wrappedKey,
      sealed: j['sealed'] == true || share.sealed,
    );
  }

  @override
  Future<Uint8List?> unwrapShareKey(IncomingShare share) async {
    final wk = share.wrappedKey;
    if (!share.sealed || wk == null || wk.isEmpty) return null;
    final secret = await _profileSecret?.call();
    if (secret == null || secret.length != 32) {
      throw NativeShareException(tr('Your profile encryption key is missing on this device.'));
    }
    try {
      final pair = await share_crypto.deriveAccountShareKeyPair(secret);
      return await share_crypto.unwrapShareKey(pair, unb64u(wk));
    } catch (_) {
      throw NativeShareException(tr('Could not open the key of this sealed share. Ask the owner to share it again.'));
    }
  }

  @override
  Future<void> leave(IncomingShare share) async {
    await _call('DELETE', '/shares/${Uri.encodeComponent(share.id)}', ok: const {200, 204, 404});
  }

  @override
  CloudFolder folderAt(String place) => isIncomingPlace(place) ? _storage.sharedFolder(place) : _storage.folderFor(place);
}
