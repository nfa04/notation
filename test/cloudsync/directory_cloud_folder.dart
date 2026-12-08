import 'dart:io';
import 'dart:typed_data';

import 'package:notes/cloudsync/cloud_folder.dart';

/// A cloud folder kept as real files below [root], so two processes (two versions of the app) can share one folder.
class DirectoryCloudFolder implements CloudFolder {
  final Directory root;
  DirectoryCloudFolder(this.root);

  File _file(String path) => File('${root.path}/$path');

  @override
  String get label => 'Directory';

  @override
  Future<List<String>> list(String dir) async {
    final d = Directory(dir.isEmpty ? root.path : '${root.path}/$dir');
    if (!d.existsSync()) return [];
    return [
      for (final e in d.listSync(followLinks: false))
        if (e is File) e.uri.pathSegments.last,
    ];
  }

  @override
  Future<Uint8List?> read(String path) async {
    final f = _file(path);
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final f = _file(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes, flush: true);
  }

  @override
  Future<void> delete(String path) async {
    final f = _file(path);
    if (f.existsSync()) f.deleteSync();
  }

  @override
  Future<void> move(String from, String to) async {
    if (from == to) return;
    final f = _file(from);
    final dir = Directory('${root.path}/$from');
    final target = _file(to);
    if (f.existsSync()) {
      target.parent.createSync(recursive: true);
      f.renameSync(target.path);
    } else if (dir.existsSync()) {
      target.parent.createSync(recursive: true);
      if (Directory(target.path).existsSync()) Directory(target.path).deleteSync(recursive: true);
      dir.renameSync(target.path);
    }
  }

  @override
  Future<Map<String, String>?> stamps(String dir) async => null;

  /// Every file below the root (relative path) with the hash of its bytes, for comparing a folder before and after.
  Map<String, int> snapshot() {
    final out = <String, int>{};
    if (!root.existsSync()) return out;
    for (final e in root.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      var h = 0;
      for (final b in e.readAsBytesSync()) {
        h = (h * 31 + b) & 0x3fffffff;
      }
      out[e.path.substring(root.path.length + 1).replaceAll('\\', '/')] = h * 1000003 + e.lengthSync();
    }
    return out;
  }
}
