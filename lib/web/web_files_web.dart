import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;
import 'package:web/web.dart' as web;

import 'chunk_store_codec.dart';
import 'lazy_file_system.dart';
import 'opfs_store_web.dart';
import 'web_storage_backend.dart';

/// The files of the web. A browser has no file system the app can open files in, so the rest of the app, which reads and
/// writes `dart:io` files, gets a file system that lives in memory. With OPFS the files are there by name and size at the start, and
/// their content is fetched when it is first wanted ([LazyFileSystem]). What is kept under /support (the PDFs and pictures of the
/// notes) is persisted in the Origin Private File System ([OpfsFileStore]) with crash-safe migration and fallback to
/// IndexedDB (`notation-files`), and restored when the page opens again.
final LazyFileSystem _fs = LazyFileSystem(MemoryFileSystem());

String _backendName = 'indexeddb';

/// Active persistence backend (`'opfs'` or `'indexeddb'`).
String get webStorageBackendName => _backendName;

void installWebFiles() {
  _fs.directory('/support').createSync(recursive: true);
  _fs.directory('/tmp').createSync(recursive: true);
  IOOverrides.global = _WebOverrides();
  PathProviderPlatform.instance = _WebPaths();
}

base class _WebOverrides extends IOOverrides {
  @override
  Directory createDirectory(String path) => _fs.directory(path);

  @override
  File createFile(String path) => _fs.file(path);

  @override
  Link createLink(String path) => _fs.link(path);

  @override
  Directory getCurrentDirectory() => _fs.directory('/');

  @override
  Directory getSystemTempDirectory() => _fs.directory('/tmp');

  @override
  Future<FileStat> stat(String path) => _fs.stat(path);

  @override
  FileStat statSync(String path) => _fs.statSync(path);

  @override
  Future<bool> fseIdentical(String a, String b) => _fs.identical(a, b);

  @override
  bool fseIdenticalSync(String a, String b) => _fs.identicalSync(a, b);

  @override
  bool fsWatchIsSupported() => false;
}

class _WebPaths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/support';

  @override
  Future<String?> getApplicationDocumentsPath() async => '/support';

  @override
  Future<String?> getTemporaryPath() async => '/tmp';

  @override
  Future<String?> getLibraryPath() async => '/support';
}

/// Restores kept files under `/support` and persists dirty changes to OPFS (or IndexedDB fallback).
///
/// On first open with OPFS support, any legacy entries in IndexedDB (`notation-files`) are migrated
/// one file at a time via [MigratingWebFileStore] before removing them from IndexedDB. Model weights stay where they are.
///
/// Large model weights (`/support/models/...`) remain lazy ([_lazy]) until [ensureWebFile] or
/// [webFileBytes] loads them directly from the active backend.
Future<void> keepWebFiles(Database db) async {
  unawaited(_askToPersist());
  final idbStore = _IndexedDbFileBackend(await _FileStore.open());
  final opfsStore = await OpfsFileStore.tryOpen();
  final WebFileBackend backend;
  if (opfsStore != null) {
    final migrating = MigratingWebFileStore(primary: opfsStore, legacy: idbStore, stays: _isWeights);
    final report = await migrating.migrateAll();
    if (report.migrated > 0 || report.failed > 0) {
      debugPrint('OPFS migration: ${report.migrated} moved, ${report.skippedExisting} kept, ${report.failed} failed');
    }
    backend = migrating;
    _backendName = 'opfs';
  } else {
    backend = idbStore;
    _backendName = 'indexeddb';
  }
  _backend = backend;
  _sizes = opfsStore;
  _fs.reader = backend.read;
  _fs.onFailure = (e) => debugPrint('$e');
  _fs.onLoaded = (path) {
    // (a file of unknown size changes what its signature says when it is loaded: it is what the store has, not a change to keep)
    if (_tracker.contains(path)) _tracker.markSynced(path, _fs.signature(path));
  };
  _fs.counts = (path) => path.startsWith('/support/') && !_isWeights(path);
  _fs.mayEvict = (path) =>
      (path == _weightsReleased || (opfsStore != null && path.startsWith('/support/') && !_isWeights(path))) &&
      _tracker.contains(path) &&
      _tracker.signatureOf(path) == _fs.signature(path);

  _openFilesChannel();
  // (the sizes are asked for a few at a time: a library has thousands of files)
  final keys = await backend.listKeys();
  for (var i = 0; i < keys.length; i += 16) {
    await Future.wait([for (final path in keys.sublist(i, i + 16 < keys.length ? i + 16 : keys.length)) _restore(backend, path)]);
  }

  // Move anything an earlier version stored inside the SQLite `web_files` table into the active backend.
  try {
    for (final row in await db.query('web_files')) {
      final path = row['path']! as String;
      final bytes = row['data']! as Uint8List;
      if (!_tracker.contains(path)) {
        await backend.write(path, bytes);
        _postFileEvent('put', path);
        final file = _fs.file(path);
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(bytes);
        _tracker.markSynced(path, _fs.signature(path));
      }
    }
    await db.execute('DROP TABLE web_files');
  } catch (_) {
    // (no such table: nothing to move)
  }

  var busy = false;
  var pendingSave = false;
  Future<void> save() async {
    if (busy) {
      pendingSave = true;
      return;
    }
    busy = true;
    try {
      do {
        pendingSave = false;
        try {
          final now = <String, int>{};
          for (final e in _fs.directory('/support').listSync(recursive: true)) {
            if (e is File) now[e.path] = _fs.signature(e.path);
          }
          final delta = _tracker.diff(now);
          for (final path in delta.dirty) {
            final sig = now[path]!;
            if (!_fs.isLoaded(path)) {
              _tracker.markSynced(path, sig); // (only its time was changed: the store has its content, and it is not here to write)
              continue;
            }
            await backend.write(path, _fs.file(path).readAsBytesSync());
            _tracker.markSynced(path, sig);
            _postFileEvent('put', path);
          }
          for (final gone in delta.deleted) {
            await backend.delete(gone);
            _tracker.markDeleted(gone);
            _postFileEvent('delete', gone);
          }
        } catch (e) {
          debugPrint('The files could not be kept in the browser: $e'); // (the next turn tries again)
        }
        _fs.trim();
      } while (pendingSave);
    } finally {
      busy = false;
    }
  }

  Timer.periodic(const Duration(seconds: 2), (_) => save());
  // Flush on both visibilitychange (hidden) and pagehide so tabs closing on mobile/desktop commit dirty writes.
  web.document.addEventListener(
      'visibilitychange',
      (web.Event _) {
        if (web.document.visibilityState == 'hidden') unawaited(save());
      }.toJS);
  web.window.addEventListener(
      'pagehide',
      (web.Event _) {
        unawaited(save());
      }.toJS);
}

/// Puts the file at [path] back: with OPFS by its size alone, else with its content.
Future<void> _restore(WebFileBackend backend, String path) async {
  if (_isWeights(path)) {
    _fs.addUnloaded(path, null); // (weights are read when a model is opened, and checked there)
  } else {
    // (a file the old store still holds, or an empty one, is read here: asking the old store for a size reads it all anyway)
    final size = await _sizes?.size(path);
    if (size != null && size > 0) {
      _fs.addUnloaded(path, size);
    } else {
      final file = _fs.file(path);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(await backend.read(path) ?? Uint8List(0));
    }
  }
  _tracker.markSynced(path, _fs.signature(path));
}

WebFileBackend? _backend;

/// The weights file [releaseWebFile] is letting go of (weights are not let go of otherwise).
String? _weightsReleased;

/// The store that can tell a size without reading (OPFS), when that is the one in use.
OpfsFileStore? _sizes;
web.BroadcastChannel? _channel;

void _openFilesChannel() {
  if (_channel != null) return;
  try {
    final ch = web.BroadcastChannel('notation-files');
    ch.onmessage = (web.MessageEvent event) {
      unawaited(_onRemoteFileEvent(event.data));
    }.toJS;
    _channel = ch;
  } catch (_) {
    // (BroadcastChannel unavailable in this browser context)
  }
}

void _postFileEvent(String op, String path) {
  final ch = _channel;
  if (ch == null) return;
  try {
    ch.postMessage(jsonEncode({'op': op, 'path': path}).toJS);
  } catch (_) {
    // (channel closed or unsupported)
  }
}

bool _hasLocalChanges(String path) => _fs.file(path).existsSync() && (!_tracker.contains(path) || _fs.signature(path) != _tracker.signatureOf(path));

/// What another tab wrote or deleted. A file that is not loaded here only gets its new size; until this has arrived, loading it
/// fails (another size, or no file) and never gives half of it or nothing.
Future<void> _onRemoteFileEvent(JSAny? raw) async {
  final backend = _backend;
  if (backend == null || raw == null || !raw.isA<JSString>()) return;
  final String op;
  final String path;
  try {
    final decoded = jsonDecode((raw as JSString).toDart);
    if (decoded is! Map) return;
    final o = decoded['op'];
    final p = decoded['path'];
    if (o is! String || p is! String || p.isEmpty) return;
    op = o;
    path = p;
  } catch (_) {
    return;
  }

  if (_hasLocalChanges(path)) return;
  final file = _fs.file(path);

  if (op == 'delete') {
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } catch (_) {}
    }
    _tracker.markDeleted(path);
    return;
  }

  if (op == 'put') {
    int? size;
    if (!_isWeights(path) && !(file.existsSync() && _fs.isLoaded(path))) size = await _sizes?.size(path);
    if (_isWeights(path) || size != null) {
      if (_hasLocalChanges(path)) return;
      _fs.addUnloaded(path, size);
    } else {
      final bytes = await backend.read(path);
      if (bytes == null || _hasLocalChanges(path)) return;
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
    }
    _tracker.markSynced(path, _fs.signature(path));
  }
}

/// Tracks what each kept file looked like when last persisted (size and mtime) to flush only dirty changes.
final WebFileDirtyTracker _tracker = WebFileDirtyTracker();

/// Large model weights: loaded on demand rather than hydrated at startup.
bool _isWeights(String path) =>
    path.startsWith('/support/models/') && RegExp(r'\.(onnx|onnx_data(_\d+)?|ort|bin)$').hasMatch(path);

/// Ensures [path] has its content in memory, reading through from the active backend on a cache miss.
Future<void> ensureWebFile(String path) async {
  final file = _fs.file(path);
  if (file.existsSync()) return _fs.load(path);
  final bytes = await _backend?.read(path); // (another tab may have made it a moment ago)
  if (bytes == null) return;
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  _tracker.markSynced(path, _fs.signature(path));
}

/// Keeps [paths] in memory until the returned function is called: for a note that is open, whose pictures are read at once by some.
Future<void Function()> holdWebFiles(Iterable<String> paths) => _fs.hold(paths);

/// Reads bytes for [path] without keeping them when they are not in memory (avoids duplicate RAM copy).
Future<Uint8List> webFileBytes(String path) async {
  if (!_fs.file(path).existsSync()) {
    final bytes = await _backend?.read(path);
    if (bytes != null) return bytes;
  }
  return _fs.readThrough(path);
}

/// Drops in-memory bytes for a clean model weight file (remains persisted in OPFS/IndexedDB).
Future<void> releaseWebFile(String path) async {
  if (!_isWeights(path) || !_tracker.contains(path) || _fs.signature(path) != _tracker.signatureOf(path)) return;
  _weightsReleased = path;
  _fs.unload(path);
  _weightsReleased = null;
}

Future<void> _askToPersist() async {
  try {
    final storage = web.window.navigator.storage;
    if (!(await storage.persisted().toDart).toDart) await storage.persist().toDart;
  } catch (_) {
    // (an older browser: it keeps what it keeps)
  }
}

/// Adapter exposing the legacy IndexedDB [_FileStore] as a [WebFileBackend].
class _IndexedDbFileBackend implements WebFileBackend {
  final _FileStore _store;
  _IndexedDbFileBackend(this._store);

  @override
  String get backendName => 'indexeddb';

  @override
  Future<Uint8List?> read(String path) => _store.get(path);

  @override
  Future<int?> size(String path) async => (await _store.get(path))?.length;

  @override
  Future<void> write(String path, Uint8List bytes) => _store.put(path, bytes);

  @override
  Future<void> delete(String path) => _store.delete(path);

  @override
  Future<List<String>> listKeys() => _store.keys();

  @override
  Future<void> clearAll() => _store.clear();
}

/// One IndexedDB object store, path -> bytes (chunked via [AtomicChunkStore]).
class _FileStore {
  static const _name = 'notation-files', _store = 'files';
  final web.IDBDatabase _db;
  late final AtomicChunkStore _chunks = AtomicChunkStore(_IdbChunkAdapter(this));
  _FileStore._(this._db);

  static Future<_FileStore> open() async {
    final request = web.window.indexedDB.open(_name, 1);
    request.onupgradeneeded = (web.Event _) {
      final db = request.result as web.IDBDatabase;
      if (!db.objectStoreNames.contains(_store)) db.createObjectStore(_store);
    }.toJS;
    return _FileStore._(await _done(request) as web.IDBDatabase);
  }

  web.IDBObjectStore _objects(String mode) => _db.transaction(_store.toJS, mode).objectStore(_store);

  Future<List<String>> keys() async => [
        for (final k in (await _done(_objects('readonly').getAllKeys()) as JSArray<JSAny?>).toDart)
          if (!(k as JSString).toDart.contains('\u0000')) k.toDart
      ];

  Future<Uint8List?> get(String path) => _chunks.get(path);

  Future<void> put(String path, Uint8List bytes) => _chunks.put(path, bytes);

  Future<void> delete(String path) => _chunks.delete(path);

  Future<void> clear() => _done(_objects('readwrite').clear());
}

class _IdbChunkAdapter implements ChunkStorageAdapter {
  final _FileStore _store;
  _IdbChunkAdapter(this._store);

  @override
  Future<Object?> getRaw(String key) async {
    final v = await _done(_store._objects('readonly').get(key.toJS));
    if (v == null) return null;
    if (v.isA<JSString>()) return (v as JSString).toDart;
    if (v.isA<JSUint8Array>()) return (v as JSUint8Array).toDart;
    return null;
  }

  @override
  Future<void> putRawBytes(String key, Uint8List bytes) =>
      _done(_store._objects('readwrite').put(bytes.toJS, key.toJS));

  @override
  Future<void> putRawMarker(String key, String marker) =>
      _done(_store._objects('readwrite').put(marker.toJS, key.toJS));

  @override
  Future<void> deleteRaw(String key) =>
      _done(_store._objects('readwrite').delete(key.toJS));

  @override
  Future<void> deleteRange(String startKey, String endKey) =>
      _done(_store._objects('readwrite').delete(web.IDBKeyRange.bound(startKey.toJS, endKey.toJS)));
}

/// What [request] gives, when it is done.
Future<JSAny?> _done(web.IDBRequest request) {
  final c = Completer<JSAny?>();
  request.onsuccess = (web.Event _) {
    c.complete(request.result);
  }.toJS;
  request.onerror = (web.Event _) {
    if (!c.isCompleted) c.completeError(StateError('IndexedDB: ${request.error?.message}'));
  }.toJS;
  return c.future;
}
