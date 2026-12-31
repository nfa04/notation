import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Dropbox and OneDrive, as far as the sync uses them.
class FakeDrive {
  late HttpServer server;
  final files = <String, Uint8List>{};
  final dirs = <String>{}; // Dropbox folders, also the empty ones
  final moves = <String>[];
  String address = '';
  final _uploads = <String, String>{};
  final _pending = <String, BytesBuilder>{};

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      try {
        await _handle(req);
      } catch (e, st) {
        // ignore: avoid_print
        print('FAKE DRIVE: $e\n$st');
        rethrow;
      }
    });
  }

  Future<void> _handle(HttpRequest req) async {
    {
      final body = Uint8List.fromList(await req.fold<List<int>>([], (a, b) => a..addAll(b)));
      void json(int code, Object data) {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(data));
        req.response.close();
      }

      final path = Uri.decodeFull(req.uri.path);
      if (req.headers.value('authorization') != 'Bearer AT' && !path.startsWith('/dl/') && !path.startsWith('/upload/')) return json(401, {'error_summary': 'expired_access_token'});

      List<String> childrenOf(String dir) => [
            for (final p in files.keys)
              if (p.startsWith('$dir/') && !p.substring(dir.length + 1).contains('/')) p.substring(dir.length + 1),
          ];
      // ---- Dropbox, as its documentation says: paths do not tell upper from lower case, a write or a move makes the folders on the
      // way, a file in the way of a folder is "file_ancestor", an item in the way of the target is "to/conflict/file" or ".../folder".
      String? keyOf(String p) => [for (final k in files.keys) if (k.toLowerCase() == p.toLowerCase()) k].firstOrNull;
      bool isDir(String p) => dirs.any((d) => d.toLowerCase() == p.toLowerCase()) || files.keys.any((k) => k.toLowerCase().startsWith('${p.toLowerCase()}/'));
      String? fileAncestor(String p) {
        final parts = p.split('/');
        for (var i = 2; i < parts.length; i++) {
          final up = parts.sublist(0, i).join('/');
          if (keyOf(up) != null) return up;
        }
        return null;
      }

      void makeDirs(String p) {
        final parts = p.split('/');
        for (var i = 2; i < parts.length; i++) {
          final up = parts.sublist(0, i).join('/');
          if (!isDir(up)) dirs.add(up);
        }
      }

      Map<String, Object?> pathArg() => (jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>();
      List<String> folderNamesOf(String dir) => {
            for (final d in dirs)
              if (d.toLowerCase().startsWith('${dir.toLowerCase()}/') && !d.substring(dir.length + 1).contains('/')) d.substring(dir.length + 1),
            for (final k in files.keys)
              if (k.toLowerCase().startsWith('${dir.toLowerCase()}/') && k.substring(dir.length + 1).contains('/')) k.substring(dir.length + 1).split('/').first,
          }.toList();
      List<Map<String, String>> entriesOf(String dir) => [
            for (final n in childrenOf(keyOf(dir) ?? dir)) {'.tag': 'file', 'name': n},
            for (final n in folderNamesOf(dir)) {'.tag': 'folder', 'name': n},
          ];
      if (path == '/2/files/list_folder') {
        final dir = pathArg()['path'] as String;
        if (dir.isNotEmpty && !isDir(dir)) return json(409, {'error_summary': 'path/not_found/..'});
        final entries = entriesOf(dir);
        return json(200, {'entries': entries.take(2).toList(), 'has_more': entries.length > 2, 'cursor': '$dir|2'});
      }
      if (path == '/2/files/list_folder/continue') {
        final cursor = (pathArg()['cursor'] as String).split('|');
        final entries = entriesOf(cursor[0]).skip(int.parse(cursor[1])).toList();
        return json(200, {'entries': entries.take(2).toList(), 'has_more': entries.length > 2, 'cursor': '${cursor[0]}|${int.parse(cursor[1]) + 2}'});
      }
      if (path == '/2/files/download') {
        final k = keyOf((jsonDecode(req.headers.value('dropbox-api-arg')!) as Map)['path'] as String);
        if (k == null) return json(409, {'error_summary': 'path/not_found/'});
        req.response
          ..statusCode = 200
          ..add(files[k]!);
        return req.response.close();
      }
      if (path == '/2/files/upload') {
        final target = (jsonDecode(req.headers.value('dropbox-api-arg')!) as Map)['path'] as String;
        if (isDir(target)) return json(409, {'error_summary': 'path/conflict/folder/.'});
        if (fileAncestor(target) != null) return json(409, {'error_summary': 'path/conflict/file_ancestor/.'});
        makeDirs(target);
        files.remove(keyOf(target));
        files[target] = body;
        return json(200, {});
      }
      if (path == '/2/files/get_metadata') {
        final p = pathArg()['path'] as String;
        if (keyOf(p) == null && !isDir(p)) return json(409, {'error_summary': 'path/not_found/.'});
        return json(200, {'.tag': keyOf(p) != null ? 'file' : 'folder'});
      }
      if (path == '/2/files/delete_v2') {
        final p = pathArg()['path'] as String;
        if (keyOf(p) == null && !isDir(p)) return json(409, {'error_summary': 'path_lookup/not_found/'});
        files.removeWhere((k, _) => k.toLowerCase() == p.toLowerCase() || k.toLowerCase().startsWith('${p.toLowerCase()}/'));
        dirs.removeWhere((d) => d.toLowerCase() == p.toLowerCase() || d.toLowerCase().startsWith('${p.toLowerCase()}/'));
        return json(200, {'metadata': {}});
      }

      if (path == '/2/files/move_v2') {
        final arg = pathArg();
        final from = arg['from_path'] as String, to = arg['to_path'] as String;
        if (arg['autorename'] != false) return json(500, {'error_summary': 'autorename must be off'});
        moves.add('$from -> $to');
        final fromKey = keyOf(from);
        if (fromKey == null && !isDir(from)) return json(409, {'error_summary': 'from_lookup/not_found/..'});
        if (from.toLowerCase() == to.toLowerCase()) return json(409, {'error_summary': 'to/conflict/${fromKey != null ? 'file' : 'folder'}/..'});
        if (to.toLowerCase().startsWith('${from.toLowerCase()}/')) return json(409, {'error_summary': 'cant_move_folder_into_itself/'});
        if (keyOf(to) != null) return json(409, {'error_summary': 'to/conflict/file/..'});
        if (isDir(to)) return json(409, {'error_summary': 'to/conflict/folder/..'});
        if (fileAncestor(to) != null) return json(409, {'error_summary': 'to/conflict/file_ancestor/..'});
        makeDirs(to);
        if (fromKey != null) {
          files[to] = files.remove(fromKey)!;
        } else {
          for (final k in [for (final k in files.keys) if (k.toLowerCase().startsWith('${from.toLowerCase()}/')) k]) {
            files[to + k.substring(from.length)] = files.remove(k)!;
          }
          final moved = [for (final d in dirs) if (d.toLowerCase() == from.toLowerCase() || d.toLowerCase().startsWith('${from.toLowerCase()}/')) d];
          dirs.removeAll(moved);
          for (final d in moved) {
            dirs.add(to + d.substring(from.length));
          }
          dirs.add(to);
        }
        return json(200, {'metadata': {}});
      }

      // ---- OneDrive
      const root = '/v1.0/me/drive/special/approot:';
      if (path.startsWith(root)) {
        final rest = path.substring(root.length);
        if (req.method == 'GET' && rest.endsWith(':/children')) {
          final dir = rest.substring(0, rest.length - ':/children'.length);
          final skip = int.tryParse(req.uri.queryParameters['skip'] ?? '') ?? 0;
          final names = childrenOf(dir).skip(skip).toList();
          if (childrenOf(dir).isEmpty) return json(404, {'error': {'code': 'itemNotFound'}});
          return json(200, {
            'value': [for (final n in names.take(1)) {'name': n, 'file': {}}],
            if (names.length > 1) '@odata.nextLink': '$address$root${Uri.encodeFull(dir)}:/children?skip=${skip + 1}',
          });
        }
        if (req.method == 'GET' && rest.endsWith(':/content')) {
          final p = rest.substring(0, rest.length - ':/content'.length);
          if (files[p] == null) return json(404, {});
          req.response
            ..statusCode = 302
            ..headers.set('location', '$address/dl${Uri.encodeFull(p)}');
          return req.response.close();
        }
        if (req.method == 'PUT' && rest.endsWith(':/content')) {
          // a small file goes up in one request
          files[rest.substring(0, rest.length - ':/content'.length)] = body;
          return json(201, {'id': 'ITEM-simple'});
        }
        if (req.method == 'POST' && rest.endsWith(':/createUploadSession')) {
          final p = rest.substring(0, rest.length - ':/createUploadSession'.length);
          final id = '${_uploads.length + 1}';
          _uploads[id] = p;
          _pending[id] = BytesBuilder();
          return json(200, {'uploadUrl': '$address/upload/$id'});
        }
        if (req.method == 'DELETE') {
          return files.remove(rest) == null ? json(404, {}) : (req.response..statusCode = 204).close();
        }
      }
      if (path.startsWith('/dl/')) {
        final f = files[path.substring('/dl'.length)];
        if (f == null) return json(404, {});
        if (req.headers.value('authorization') != null) return json(400, {'error': 'the sign-in was passed on'});
        req.response
          ..statusCode = 200
          ..add(f);
        return req.response.close();
      }
      if (path.startsWith('/upload/')) {
        final id = path.substring('/upload/'.length);
        _pending[id]!.add(body);
        final m = RegExp(r'bytes (\d+)-(\d+)/(\d+)').firstMatch(req.headers.value('content-range')!)!;
        if (int.parse(m.group(2)!) + 1 < int.parse(m.group(3)!)) return json(202, {});
        files[_uploads[id]!] = _pending[id]!.toBytes();
        return json(201, {'id': 'ITEM$id'});
      }
      json(404, {});
    }
  }

  Future<void> stop() => server.close(force: true);
}
