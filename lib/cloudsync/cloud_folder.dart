import 'dart:async';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../data/note_file_service.dart';

/// A folder on cloud storage the devices of one person can all reach, as the sync through a folder (see `FolderSync`) uses it:
/// named files in directories below a root, read, written and removed one at a time. Paths are written `dir/name` with `/`; the
/// root is the folder the person chose and is made when the first file is written.
abstract class CloudFolder {
  /// What the person calls it ("Nextcloud").
  String get label;

  /// The names of the files directly in [dir] (empty when there is no such directory).
  Future<List<String>> list(String dir);

  /// The file at [path], or null when there is none.
  Future<Uint8List?> read(String path);

  /// Writes [bytes] as the file at [path] (the directories on the way are made); an existing file is replaced.
  Future<void> write(String path, Uint8List bytes);

  /// Removes the file at [path]; nothing happens when there is none.
  Future<void> delete(String path);

  /// Moves (or renames) the file at [from] to [to] without reading or writing its content: the directories on the way to [to] are made, a
  /// file already at [to] is replaced, and nothing happens when there is no file at [from] (so a move that was done before, or whose
  /// source was removed by another device, is no error). A directory (everything below it) can be moved the same way where the service does
  /// that in one request: Nextcloud (WebDAV MOVE), Dropbox, Google Drive and OneDrive (the folder is changed in place, what is below it
  /// follows). An S3 bucket has no directories, so there the keys below the prefix are copied and removed one at a time (not in one step).
  Future<void> move(String from, String to);

  /// One request that says what changed without reading it: a token for [dir] itself (under the key `''`) and one for every entry
  /// directly in it (directories too), each changing whenever anything in that file or directory does. A service that keeps this for
  /// directories as well (a Nextcloud does: the ETag of a directory follows what is below it) lets a sync see that nothing changed
  /// in one request. Null when the service cannot say (then everything is asked, as before); an entry that is not in the map does
  /// not exist.
  Future<Map<String, String>?> stamps(String dir);
}

/// What a backend can do, declared once next to its code (`static const capabilities`). The sync asks this and never which service it is.
/// The conformance test (`test/cloudsync/backend_conformance_test.dart`) holds every declaration against what the folder really does.
class CloudCapabilities {
  /// Its folders are [ConditionalFolder]s: a file can be replaced only while it is still the one that was seen.
  final bool conditionalWrites;

  /// [CloudFolder.stamps] answers, also for directories: a run can see in one request that nothing changed, and taking in changes
  /// made outside the app is possible.
  final bool changeStamps;

  /// A note in the folder can be edited live by several people (rooms of the Notation server).
  final bool liveRooms;

  const CloudCapabilities({this.conditionalWrites = false, this.changeStamps = false, this.liveRooms = false});

  /// Read, write, list, move and delete only.
  static const basic = CloudCapabilities();
}

/// A cloud folder that can say which folders a folder of the account holds, for a picker (not every service needs to: sync does not).
abstract interface class BrowsableFolder {
  /// The names of the folders directly in [path], a folder of the whole account (`/` between the names, '' is the top), whatever
  /// root this object was made for.
  Future<List<String>> subfolders(String path);
}

/// A cloud folder that can replace a file only if it is still the one that was seen (the ETag the service gave for it), so that a change
/// made by someone else in between is not written over.
abstract interface class ConditionalFolder {
  /// Like [CloudFolder.write], but only when the file at [path] still has [etag]; otherwise nothing is written and [CloudWriteConflict] is
  /// thrown.
  Future<void> writeIfMatch(String path, Uint8List bytes, String etag);

  /// Removes the file or directory at [path] only when it still has [etag] (as [CloudFolder.stamps] gave it: under the key `''` for a
  /// directory); otherwise nothing is removed and [CloudWriteConflict] is thrown. A directory that has got a file since is no longer the
  /// one that was seen, so removing it (on WebDAV that removes everything below it) is refused.
  Future<void> deleteIfMatch(String path, String etag);
}

/// A cloud folder that did not do what was asked, with words for the person.
class CloudFolderException implements Exception {
  final String message;

  /// The HTTP status of the answer, when there was one.
  final int? status;

  /// How long the service asked to wait before trying again (`Retry-After`).
  final Duration? retryAfter;

  const CloudFolderException(this.message, [this.status, this.retryAfter]);

  /// Whether trying again may help: the service is busy or had a hiccup, not "no" (login, full, not allowed).
  bool get transient => const {408, 429, 500, 502, 503, 504}.contains(status);

  @override
  String toString() => message;
}

/// A write that was refused because the file is not the one that was seen any more (HTTP 412). Trying again does not help.
class CloudWriteConflict extends CloudFolderException {
  const CloudWriteConflict([String message = 'The file was changed meanwhile.']) : super(message, 412);
}

/// The account the folder needs is not usable on this device (no login, no password in the keystore): every request would fail the same
/// way, so a run stops at the first one and says so once, instead of once for every file.
class CloudAccountMissing extends CloudFolderException {
  const CloudAccountMissing(super.message);
}

/// [path] as it is, unless it has a `.` or `..` part: a service (or the HTTP client in front of it) resolves those, so the request would
/// go to a file outside the folder. The app never makes such a path; one that has them came from somebody else's file.
String checkedCloudPath(String path) {
  if (path.split(RegExp(r'[/\\]')).any((s) => s == '.' || s == '..')) throw const CloudFolderException('The path leads out of the folder.');
  return path;
}

/// A folder that tries again when the service is busy or the connection hiccups (a big sync is many small requests, and a service
/// that answers "slow down" or a connection that drops for a second should not end it). Gives up after the [delays] have passed.
/// Everything the app does in a cloud folder goes through one of these, so a path that leads out of the folder is refused here
/// ([checkedCloudPath]), whatever the service.
class RetryingFolder implements CloudFolder, ConditionalFolder {
  static final Random _defaultRandom = Random();
  static const _maxRetryAfter = Duration(seconds: 60);

  final CloudFolder inner;
  final List<Duration> delays;
  final Random? _random;
  final Future<void> Function(Duration)? _sleep;

  const RetryingFolder(
    this.inner, {
    this.delays = const [Duration(seconds: 1), Duration(seconds: 4), Duration(seconds: 10)],
    Random? random,
    Future<void> Function(Duration)? sleep,
  })  : _random = random,
        _sleep = sleep;

  @override
  String get label => inner.label;

  static bool _again(Object e) {
    if (e is CloudFolderException) return e.transient;
    if (e is DioException) {
      return switch (e.type) {
        DioExceptionType.connectionError || DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout => true,
        DioExceptionType.badResponse => const {408, 429, 500, 502, 503, 504}.contains(e.response?.statusCode),
        _ => false,
      };
    }
    return e is TimeoutException;
  }

  Duration _delayFor(Object e, int attempt) {
    if (e is CloudFolderException && e.retryAfter != null) {
      final ms = e.retryAfter!.inMilliseconds;
      if (ms <= 0) return Duration.zero;
      return Duration(milliseconds: min(ms, _maxRetryAfter.inMilliseconds));
    }
    final capMs = delays[attempt].inMilliseconds;
    if (capMs <= 0) return Duration.zero;
    final half = capMs ~/ 2;
    final r = _random ?? _defaultRandom;
    return Duration(milliseconds: half + r.nextInt(capMs - half + 1));
  }

  Future<T> _try<T>(Future<T> Function() job) async {
    for (var i = 0;; i++) {
      try {
        return await job();
      } catch (e) {
        if (i >= delays.length || !_again(e)) rethrow;
        await (_sleep ?? Future<void>.delayed)(_delayFor(e, i));
      }
    }
  }

  @override
  Future<List<String>> list(String dir) => _try(() => inner.list(checkedCloudPath(dir)));

  @override
  Future<Uint8List?> read(String path) => _try(() => inner.read(checkedCloudPath(path)));

  @override
  Future<void> write(String path, Uint8List bytes) => _try(() => inner.write(checkedCloudPath(path), bytes));

  /// A conflict is no hiccup: it is not tried again.
  @override
  Future<void> writeIfMatch(String path, Uint8List bytes, String etag) {
    final i = inner;
    return _try(() => i is ConditionalFolder ? (i as ConditionalFolder).writeIfMatch(checkedCloudPath(path), bytes, etag) : i.write(checkedCloudPath(path), bytes));
  }

  /// A conflict is no hiccup: it is not tried again. Where the inner folder cannot remove conditionally, nothing is removed.
  @override
  Future<void> deleteIfMatch(String path, String etag) {
    final i = inner;
    if (i is! ConditionalFolder) throw const CloudFolderException('The service cannot remove a folder that is still the one that was seen.');
    return _try(() => (i as ConditionalFolder).deleteIfMatch(checkedCloudPath(path), etag));
  }

  @override
  Future<void> delete(String path) => _try(() => inner.delete(checkedCloudPath(path)));

  @override
  Future<void> move(String from, String to) => _try(() => inner.move(checkedCloudPath(from), checkedCloudPath(to)));

  @override
  Future<Map<String, String>?> stamps(String dir) =>
      _try(() => inner.stamps(checkedCloudPath(dir)));
}

/// The directory at the top of a synced folder that holds the files of the shared layout (see `FolderLayout.shared`).
const kSyncDir = '.notation-sync';

/// Whether a move from [from] to [to] cannot be done because one path is inside the other (a directory into itself, or onto a directory
/// that holds it, where replacing the target would remove the source with it).
bool movesIntoItself(String from, String to) => to.startsWith('$from/') || from.startsWith('$to/');

extension NoteFileCloudExport on NoteFileService {
  /// Like [NoteFileService.exportInto], into a folder on cloud storage: returns the file name, or null if there is no such note.
  Future<String?> exportIntoCloud(String noteId, CloudFolder folder) async {
    final name = await fileNameForNote(noteId);
    if (name == null) return null;
    final bytes = await exportBytes(noteId);
    if (bytes == null) return null;
    await folder.write(name, bytes);
    final tail = name.substring(name.lastIndexOf(' ('));
    try {
      for (final other in await folder.list('')) {
        if (other != name && other.endsWith(tail)) await folder.delete(other);
      }
    } catch (_) {
      // the folder cannot be listed: the new file is there all the same
    }
    return name;
  }
}
