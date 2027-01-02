import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Enough of a Nextcloud for sharing: WebDAV folder and file, the sharing API, and the public download.
class FakeNextcloud {
  /// The directories asked for, in order, the ones that exist, and how slow making one is. With [strictParents] a file cannot be put in a
  /// directory that was not made (as on a real server).
  final List<String> mkcolRequests = [];
  final Set<String> madeDirs = {};
  Duration mkcolDelay = Duration.zero;
  bool strictParents = false;

  late HttpServer server;
  final files = <String, Uint8List>{};
  final shares = <String, String>{}; // token -> path
  final folders = <String>{};
  final shareRights = <String, int>{};
  final dropped = <String>[]; // names that guests left
  String user = 'alice', password = 'app-pw';
  bool linkSharing = true;

  /// While true every request fails, as when there is no network.
  bool down = false;
  int mkcols = 0;
  final deletes = <String>[];
  final moves = <String>[];
  String? lastExpire;

  /// When true PROPFIND gives the ETag of every file (it changes with each write) and of every directory (it changes with anything below
  /// it), and a PUT with `If-Match` is refused with 412 when the file's ETag is another one (or the file is not there).
  bool etags = false;

  /// When true PROPFIND lists only what is directly in the directory (files and directories), as `Depth: 1` asks, and a DELETE with
  /// `If-Match` is refused with 412 when what is there has another ETag.
  bool depthOne = false;
  final _versions = <String, int>{};
  int _tick = 0;
  int conflicts = 0;

  /// The ETag the file at [path] (as in [files]) has now, quoted as a server writes it.
  String etagOf(String path) => '"f${_versions[path] ?? 0}"';

  /// Changes the file at [path] as if somebody did it outside (a web page): its ETag changes.
  void editOutside(String path, Uint8List bytes) {
    files[path] = bytes;
    _versions[path] = ++_tick;
  }

  String _dirEtag(String folder) => '"d${files.keys.where((k) => k.startsWith('$folder/')).map((k) => '$k${_versions[k]}').join('|').hashCode}"';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = Uri.decodeFull(req.uri.path);
      final bytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
      bool authed() => req.headers.value('authorization') == 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
      void reply(int code, [String body = '', String type = 'text/plain']) {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.parse(type)
          ..write(body);
        req.response.close();
      }

      if (down) return reply(503, 'no network');

      if (path.startsWith('/s/') && path.endsWith('/download')) {
        final token = path.split('/')[2];
        final file = shares[token];
        if (file == null || files[file] == null) return reply(404);
        req.response
          ..statusCode = 200
          ..add(files[file]!);
        return req.response.close();
      }
      // a guest leaving a file in a shared folder ("file drop"): the token is the user name, no password
      if (path.startsWith('/public.php/webdav/')) {
        final auth = req.headers.value('authorization') ?? '';
        final token = utf8.decode(base64Decode(auth.replaceFirst('Basic ', ''))).split(':').first;
        final folder = shares[token];
        if (folder == null || shareRights[token] != 4 || !folders.contains(folder)) return reply(401);
        if (req.method != 'PUT') return reply(403); // (create only: no reading, no changing)
        var name = path.substring('/public.php/webdav/'.length);
        var target = '$folder/$name';
        for (var n = 2; files.containsKey(target); n++) {
          target = '$folder/$name ($n)'; // a file drop does not replace what is there
        }
        files[target] = Uint8List.fromList(bytes);
        dropped.add(name);
        return reply(201);
      }
      if (!authed()) return reply(401);
      final base = '/remote.php/dav/files/$user/';
      if (req.method == 'MKCOL' && path.startsWith(base)) {
        final folder = '/${path.substring(base.length)}';
        mkcolRequests.add(folder);
        if (mkcolDelay > Duration.zero) await Future<void>.delayed(mkcolDelay);
        madeDirs.add(folder);
        final isRoot = !folder.substring(1).contains('/');
        if (isRoot) return reply(mkcols++ == 0 ? 201 : 405);
        folders.add(folder);
        return reply(201);
      }
      if (req.method == 'PROPFIND' && path.startsWith(base)) {
        var folder = '/${path.substring(base.length)}';
        if (etags && folder.length > 1 && folder.endsWith('/')) folder = folder.substring(0, folder.length - 1);
        if (!folders.contains(folder) && !(etags && madeDirs.contains(folder))) return reply(404);
        final below = files.keys.where((k) => k.startsWith('$folder/'));
        final entries = [
          '$folder/',
          if (!depthOne) ...below,
          if (depthOne) ...{for (final k in below) k.indexOf('/', folder.length + 1) < 0 ? k : k.substring(0, k.indexOf('/', folder.length + 1) + 1)},
        ];
        final xml = '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">${[for (final e in entries) '<d:response><d:href>/remote.php/dav/files/$user${Uri.encodeFull(e)}</d:href>${etags ? '<d:propstat><d:prop><d:getetag>${e.endsWith('/') ? _dirEtag(depthOne ? e.substring(0, e.length - 1) : folder) : etagOf(e)}</d:getetag></d:prop></d:propstat>' : ''}</d:response>'].join()}</d:multistatus>';
        return reply(207, xml, 'application/xml');
      }
      if (req.method == 'GET' && path.startsWith(base)) {
        final f = files['/${path.substring(base.length)}'];
        if (f == null) return reply(404);
        req.response
          ..statusCode = 200
          ..add(f);
        return req.response.close();
      }
      if (req.method == 'DELETE' && path.startsWith(base)) {
        deletes.add(path.substring(base.length - 1));
        final ifMatch = req.headers.value('if-match');
        if (depthOne && ifMatch != null) {
          final there = path.substring(base.length - 1);
          if (ifMatch != (files.containsKey(there) ? etagOf(there) : _dirEtag(there))) return reply(412);
        }
        return reply(files.remove(path.substring(base.length - 1)) == null ? 404 : 204);
      }
      if (req.method == 'MOVE' && path.startsWith(base)) {
        // a file or a directory with what is below it; the directory of the target has to be there
        final from = path.substring(base.length - 1);
        final to = Uri.decodeFull(Uri.parse(req.headers.value('destination') ?? '').path).substring(base.length - 1);
        moves.add('$from -> $to');
        if (req.headers.value('overwrite') != 'T') return reply(412);
        final slash = to.lastIndexOf('/');
        if (strictParents && slash > 0 && !madeDirs.contains(to.substring(0, slash))) return reply(409);
        final isDir = folders.contains(from);
        if (!files.containsKey(from) && !isDir) return reply(404);
        final replaced = files.containsKey(to);
        for (final k in [for (final k in files.keys) if (k == from || k.startsWith('$from/')) k]) {
          files[to + k.substring(from.length)] = files.remove(k)!;
        }
        if (isDir) {
          for (final d in [for (final d in folders) if (d == from || d.startsWith('$from/')) d]) {
            folders
              ..remove(d)
              ..add(to + d.substring(from.length));
            madeDirs
              ..remove(d)
              ..add(to + d.substring(from.length));
          }
        }
        return reply(replaced ? 204 : 201);
      }
      if (req.method == 'PUT' && path.startsWith(base)) {
        final file = path.substring(base.length - 1);
        if (strictParents && file.lastIndexOf('/') > 0 && !madeDirs.contains(file.substring(0, file.lastIndexOf('/')))) return reply(409);
        final ifMatch = req.headers.value('if-match');
        if (ifMatch != null && (!files.containsKey(file) || ifMatch != etagOf(file))) {
          conflicts++;
          return reply(412);
        }
        files[file] = Uint8List.fromList(bytes);
        _versions[file] = ++_tick;
        return reply(201);
      }
      if (req.method == 'POST' && path == '/ocs/v2.php/apps/files_sharing/api/v1/shares') {
        if (!linkSharing) return reply(403, jsonEncode({'ocs': {'meta': {'statuscode': 403}, 'data': []}}), 'application/json');
        final form = Uri.splitQueryString(utf8.decode(bytes));
        lastExpire = form['expireDate'];
        final rights = int.tryParse(form['permissions'] ?? '') ?? 0;
        final isFolder = folders.contains(form['path']);
        if (form['shareType'] != '3' || !((rights == 1 && files.containsKey(form['path'])) || (rights == 4 && isFolder))) return reply(404);
        final token = 'tok${shares.length + 1}abc';
        shares[token] = form['path']!;
        shareRights[token] = rights;
        return reply(200, jsonEncode({'ocs': {'meta': {'statuscode': 200}, 'data': {'token': token}}}), 'application/json');
      }
      reply(404);
    });
  }

  /// The path of the file a public link downloads.
  String? pathOf(Uri link) => shares[link.pathSegments[1]];

  Future<void> stop() => server.close(force: true);
  String get address => 'http://127.0.0.1:${server.port}';
}

