import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file/file.dart' as f;
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;
import 'package:web/web.dart' as web;

import 'chunk_store_codec.dart';
import 'opfs_store_web.dart';
import 'web_storage_backend.dart';

/// The files of the web. A browser has no file system the app can open files in, so the rest of the app, which reads and
/// writes `dart:io` files, gets a file system that lives in memory. What is kept under /support (the PDFs and pictures of the
/// notes) is persisted in the Origin Private File System ([OpfsFileStore]) with crash-safe migration and fallback to
/// IndexedDB (`notation-files`), and restored when the page opens again.
final MemoryFileSystem _fs = MemoryFileSystem();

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

  _openFilesChannel();
  for (final path in await backend.listKeys()) {
    final file = _fs.file(path);
    file.parent.createSync(recursive: true);
    if (_isWeights(path)) {
      file.writeAsBytesSync(const []);
      _lazy.add(path);
    } else {
      file.writeAsBytesSync(await backend.read(path) ?? Uint8List(0));
    }
    _tracker.markSynced(path, _signature(file));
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
        _tracker.markSynced(path, _signature(file));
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
            if (e is f.File) now[e.path] = _signature(e);
          }
          final delta = _tracker.diff(now);
          for (final path in delta.dirty) {
            final sig = now[path]!;
            _lazy.remove(path); // (written anew: backend copy is stale)
            await backend.write(path, _fs.file(path).readAsBytesSync());
            _tracker.markSynced(path, sig);
            _postFileEvent('put', path);
          }
          for (final gone in delta.deleted) {
            await backend.delete(gone);
            _tracker.markDeleted(gone);
            _lazy.remove(gone);
            _postFileEvent('delete', gone);
          }
        } catch (e) {
          debugPrint('The files could not be kept in the browser: $e'); // (the next turn tries again)
        }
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

WebFileBackend? _backend;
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

bool _hasLocalChanges(f.File file, String path) =>
    file.existsSync() && (!_tracker.contains(path) || _signature(file) != _tracker.signatureOf(path));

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

  final file = _fs.file(path);
  if (_hasLocalChanges(file, path)) return;

  if (op == 'delete') {
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } catch (_) {}
    }
    _tracker.markDeleted(path);
    _lazy.remove(path);
    return;
  }

  if (op == 'put') {
    if (_isWeights(path)) {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(const []);
      _tracker.markSynced(path, _signature(file));
      _lazy.add(path);
      return;
    }
    final bytes = await backend.read(path);
    if (bytes == null || _hasLocalChanges(file, path)) return;
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes);
    _tracker.markSynced(path, _signature(file));
    _lazy.remove(path);
  }
}

/// Tracks what each kept file looked like when last persisted (size and mtime) to flush only dirty changes.
final WebFileDirtyTracker _tracker = WebFileDirtyTracker();

/// Files that live in the backend but stay empty in memory until needed.
final Set<String> _lazy = {};

/// Large model weights: loaded on demand rather than hydrated at startup.
bool _isWeights(String path) =>
    path.startsWith('/support/models/') && RegExp(r'\.(onnx|onnx_data(_\d+)?|ort|bin)$').hasMatch(path);

/// Ensures [path] has its content in memory, reading through from the active backend on a cache miss.
Future<void> ensureWebFile(String path) async {
  final file = _fs.file(path);
  if (!_lazy.contains(path) && file.existsSync()) return;
  final bytes = await _backend?.read(path);
  if (bytes == null) return;
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  _tracker.markSynced(path, _signature(file));
  _lazy.remove(path);
}

/// Reads bytes for [path] directly from the active backend when lazy or missing in memory (avoids duplicate RAM copy).
Future<Uint8List> webFileBytes(String path) async {
  final file = _fs.file(path);
  if (_lazy.contains(path) || !file.existsSync()) {
    final bytes = await _backend?.read(path);
    if (bytes != null) return bytes;
  }
  return file.readAsBytes();
}

/// Drops in-memory bytes for a clean model weight file (remains persisted in OPFS/IndexedDB).
Future<void> releaseWebFile(String path) async {
  if (!_isWeights(path) || !_tracker.contains(path) || _lazy.contains(path)) return;
  final file = _fs.file(path);
  if (_signature(file) != _tracker.signatureOf(path)) return;
  file.writeAsBytesSync(const []);
  _tracker.markSynced(path, _signature(file));
  _lazy.add(path);
}

Future<void> _askToPersist() async {
  try {
    final storage = web.window.navigator.storage;
    if (!(await storage.persisted().toDart).toDart) await storage.persist().toDart;
  } catch (_) {
    // (an older browser: it keeps what it keeps)
  }
}

int _signature(f.File file) => Object.hash(file.lengthSync(), file.lastModifiedSync().microsecondsSinceEpoch);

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
