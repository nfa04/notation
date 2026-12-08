import 'dart:typed_data';

import 'package:notes/cloudsync/cloud_folder.dart';

/// A cloud folder that counts what is written and removed, path by path (what a service shows as "created", "changed" and "deleted"),
/// and passes everything on to [inner].
class RecordingCloudFolder implements CloudFolder {
  final CloudFolder inner;
  RecordingCloudFolder(this.inner);

  final Map<String, int> written = {};
  final Map<String, int> removed = {};

  /// Forgets what was counted so far.
  void reset() {
    written.clear();
    removed.clear();
  }

  @override
  String get label => inner.label;

  @override
  Future<List<String>> list(String dir) => inner.list(dir);

  @override
  Future<Uint8List?> read(String path) => inner.read(path);

  @override
  Future<void> write(String path, Uint8List bytes) async {
    await inner.write(path, bytes);
    written[path] = (written[path] ?? 0) + 1;
  }

  @override
  Future<void> delete(String path) async {
    await inner.delete(path);
    removed[path] = (removed[path] ?? 0) + 1;
  }

  @override
  Future<Map<String, String>?> stamps(String dir) => inner.stamps(dir);
}
