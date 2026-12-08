import 'dart:async';
import 'dart:typed_data';

import 'package:notes/cloudsync/cloud_folder.dart';

/// A cloud folder in memory, with a way to make writes fail (the network drops).
class MemoryCloudFolder implements CloudFolder, ConditionalFolder {
  final Map<String, Uint8List> files = {};
  int writes = 0;

  /// Every write and removal, in order (the path and the number of bytes written; removals have none).
  final List<({String path, int bytes})> writeLog = [];
  final List<String> deleteLog = [];

  /// The files of lecture recordings: the pieces and markers in the directory every device of the folder shares (`<dir>/<name>.<n>` or
  /// `<dir>/<name>.i`, directly below the top, whereas the files of a device are one directory further down or have no dot).
  static bool isRecordingFile(String path) => RegExp(r'^[^/]+/[0-9a-f]{24}\.(i|\d+)$').hasMatch(path);

  Iterable<String> get recordingFiles => files.keys.where(isRecordingFile);

  /// When set, the n-th write from now on throws.
  int? failWriteAfter;

  /// While set, removing a file whose path starts with it throws.
  String? failDeletePrefix;

  /// While set, every read, write and listing waits for it (a slow or stalled service).
  Completer<void>? hold;

  /// How many reads, writes and listings there were.
  int calls = 0;

  /// How many times [stamps] was asked.
  int stampCalls = 0;

  /// When false the folder cannot say what changed ([stamps] answers null), like a service that has no ETags for directories.
  bool canStamp = true;

  /// The write (or removal) a file last had, to tell what changed.
  final Map<String, int> _version = {};
  int _tick = 0;

  /// How many listings there were, and how many requests were being waited for at once at most.
  int listings = 0;
  int inFlight = 0, maxInFlight = 0;

  /// The largest file read or written so far (a file is whole in memory at both ends, so this is what one request buffers), and the
  /// largest one under each top directory of the folder's paths (`dir/sub/name`: by `sub`).
  int maxPayload = 0;
  final Map<String, int> maxPayloadBy = {};

  void _seen(String path, int length) {
    if (length > maxPayload) maxPayload = length;
    final parts = path.split('/');
    final sub = parts.length > 2 ? parts[1] : '';
    if (length > (maxPayloadBy[sub] ?? 0)) maxPayloadBy[sub] = length;
  }

  /// How long every request takes (a service on the other side of the world).
  Duration latency = Duration.zero;

  Future<void> _wait() async {
    calls++;
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      final h = hold;
      if (h != null) await h.future;
      if (latency > Duration.zero) await Future<void>.delayed(latency);
    } finally {
      inFlight--;
    }
  }

  @override
  String get label => 'Memory';

  @override
  Future<List<String>> list(String dir) async {
    listings++;
    await _wait();
    return [
      for (final p in files.keys)
        if (dir.isEmpty ? !p.contains('/') : p.startsWith('$dir/') && !p.substring(dir.length + 1).contains('/')) dir.isEmpty ? p : p.substring(dir.length + 1),
    ];
  }

  @override
  Future<Uint8List?> read(String path) async {
    await _wait();
    final got = files[path];
    if (got != null) _seen(path, got.length);
    return got;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    await _wait();
    final left = failWriteAfter;
    if (left != null) {
      if (left <= 0) {
        failWriteAfter = null;
        throw const CloudFolderException('the network dropped');
      }
      failWriteAfter = left - 1;
    }
    writes++;
    writeLog.add((path: path, bytes: bytes.length));
    _seen(path, bytes.length);
    files[path] = Uint8List.fromList(bytes);
    _version[path] = ++_tick;
  }

  /// What [stamps] gives for the file at [path] (its ETag).
  String etagOf(String path) => '${'$path@${_version[path]}'.hashCode}-1';

  /// How many conditional writes were refused, and what runs just before one is checked (a test changes the file there: an edit made
  /// outside between a scan and the write).
  int conflicts = 0;
  FutureOr<void> Function(String path)? beforeConditionalWrite;

  @override
  Future<void> writeIfMatch(String path, Uint8List bytes, String etag) async {
    await beforeConditionalWrite?.call(path);
    if (files.containsKey(path) && etagOf(path) != etag) {
      conflicts++;
      throw const CloudWriteConflict();
    }
    await write(path, bytes);
  }

  @override
  Future<void> delete(String path) async {
    await _wait();
    final prefix = failDeletePrefix;
    if (prefix != null && path.startsWith(prefix)) throw const CloudFolderException('the service said no');
    deleteLog.add(path);
    files.remove(path);
  }

  /// Moves a file, or every file below a directory; what is at the target is replaced, nothing happens when there is nothing at [from].
  @override
  Future<void> move(String from, String to) async {
    await _wait();
    final prefix = failDeletePrefix;
    if (prefix != null && from.startsWith(prefix)) throw const CloudFolderException('the service said no');
    moves++;
    if (from == to) return;
    for (final p in [for (final k in files.keys) if (k == from || k.startsWith('$from/')) k]) {
      files[to + p.substring(from.length)] = files.remove(p)!;
      _version[to + p.substring(from.length)] = ++_tick;
    }
  }

  /// How many moves there were.
  int moves = 0;

  /// A token for a directory that changes with anything below it, like the ETag of a Nextcloud.
  @override
  Future<Map<String, String>?> stamps(String dir) async {
    stampCalls++;
    await _wait();
    if (!canStamp) return null;
    final prefix = dir.isEmpty ? '' : '$dir/';
    final below = [for (final p in files.keys) if (p.startsWith(prefix)) p]..sort();
    if (below.isEmpty) return const {};
    String token(Iterable<String> paths) => '${[for (final p in paths) '$p@${_version[p]}'].join('|').hashCode}-${paths.length}';
    final out = <String, String>{'': token(below)};
    final entries = {for (final p in below) p.substring(prefix.length).split('/').first};
    for (final e in entries) {
      out[e] = token([for (final p in below) if (p.substring(prefix.length) == e || p.substring(prefix.length).startsWith('$e/')) p]);
    }
    return out;
  }
}
