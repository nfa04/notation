import 'dart:convert';

import 'package:dio/dio.dart';

import '../cloudsync/cloud_folder.dart';
import '../collab/notation_server_account.dart';
import '../collab/notation_server_storage.dart';
import '../l10n/language.dart';
import 'native_share_provider.dart';

/// Sharing a folder with the other accounts of the same Notation Server (`/api/people`, `/api/shares`). The files of a share are the
/// files of the owner, read and written through `/api/store/shared/<id>` by the person it is shared with; the owner keeps using the
/// plain `/api/store` paths. The quota of the files is the owner's. For now only readable (transparent) accounts can share: the server
/// can not hand over files it cannot read.
class NotationServerShares extends NativeShareProvider {
  final NotationServerStorage _storage;

  NotationServerShares(this._storage);

  @override
  String get id => 'notation-server';

  @override
  String get label => tr('Notation server');

  @override
  bool get available => _storage.available;

  @override
  String? get unsupportedReason =>
      _storage.mode == 'transparent' ? null : tr('Sharing needs a readable account on the Notation server. A sealed account cannot share for now.');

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
      throw NativeShareException(tr('Could not reach the Notation server: {error}', {'error': e.message ?? e.type.name}));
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
      (409, 'mode_blind') => tr('Sharing needs a readable account on the Notation server. A sealed account cannot share for now.'),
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

  @override
  Future<List<SharePerson>> searchPeople(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    final j = await _call('GET', '/people', query: {'q': q});
    return [
      for (final p in ((j as Map?)?['people'] as List? ?? const []).whereType<Map>())
        SharePerson('${p['username']}', '${p['username']}'),
    ];
  }

  @override
  Future<ProviderShare> share(String place, SharePerson person, ShareRole role) async {
    final j = await _call('POST', '/shares', body: {'place': place, 'username': person.id, 'role': role.id});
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
        ),
    ];
  }

  @override
  Future<IncomingShare> accept(IncomingShare share) async {
    if (!share.pending) return share;
    final j = await _call('POST', '/shares/${Uri.encodeComponent(share.id)}/accept') as Map;
    return IncomingShare(id: share.id, name: share.name, owner: share.owner, role: _role(j['role']), place: '${j['id'] ?? share.id}');
  }

  @override
  Future<void> leave(IncomingShare share) async {
    await _call('DELETE', '/shares/${Uri.encodeComponent(share.id)}', ok: const {200, 204, 404});
  }

  @override
  CloudFolder folderAt(String place) => isIncomingPlace(place) ? _storage.sharedFolder(place) : _storage.folderFor(place);
}
