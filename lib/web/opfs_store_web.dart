import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'web_storage_backend.dart';

extension type _JsAsyncIterator(JSObject _) implements JSObject {
  external JSPromise<_JsIteratorResult> next();
}

extension type _JsIteratorResult(JSObject _) implements JSObject {
  external bool get done;
  external JSAny? get value;
}

extension type _JsDirIterable(JSObject _) implements JSObject {
  external _JsAsyncIterator values();
}

/// Origin Private File System (OPFS) implementation of [WebFileBackend].
///
/// Stores each file directly inside nested directories under `notation-files/` using atomic
/// `createWritable()` commits — no 32 MB chunking is required.
class OpfsFileStore implements WebFileBackend {
  static const String defaultRootDirName = 'notation-files';
  static const String _probeFileName = '.probe';

  final String rootDirName;
  final web.FileSystemDirectoryHandle _root;

  OpfsFileStore._(this._root, this.rootDirName);

  @override
  String get backendName => 'opfs';

  /// Probes OPFS availability and verifies `createWritable()` works (Safari in restricted modes
  /// can expose `getDirectory()` without writable streams). Returns `null` when unavailable.
  ///
  /// A store that has files in it is opened without the write: it worked before, and when the write fails now (the disk is full) the
  /// files are still there to be read. Falling back to IndexedDB then would show a library without them.
  static Future<OpfsFileStore?> tryOpen({String rootDirName = defaultRootDirName}) async {
    try {
      final storageRoot = await web.window.navigator.storage.getDirectory().toDart;
      final dir = await storageRoot.getDirectoryHandle(
        rootDirName,
        web.FileSystemGetDirectoryOptions(create: true),
      ).toDart;

      final store = OpfsFileStore._(dir, rootDirName);
      if (await store._hasFiles()) return store;

      // Verify atomic writable streams work on this browser context before committing to OPFS.
      final probeHandle = await dir.getFileHandle(
        _probeFileName,
        web.FileSystemGetFileOptions(create: true),
      ).toDart;
      final writable = await probeHandle.createWritable().toDart;
      try {
        await writable.write(Uint8List.fromList(const [1, 2, 3]).toJS).toDart;
        await writable.close().toDart;
      } catch (_) {
        try {
          await writable.abort().toDart;
        } catch (_) {}
        rethrow;
      } finally {
        try {
          await dir.removeEntry(_probeFileName).toDart;
        } catch (_) {}
      }

      return store;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _hasFiles() async {
    final iterator = (_root as _JsDirIterable).values();
    while (true) {
      final result = await iterator.next().toDart;
      if (result.done) return false;
      final value = result.value;
      if (value != null && (value as web.FileSystemHandle).name != _probeFileName) return true;
    }
  }

  /// Removes the entire OPFS directory for [rootDirName], ignoring missing directories or unsupported browsers.
  static Future<void> wipeAll({String rootDirName = defaultRootDirName}) async {
    try {
      final storageRoot = await web.window.navigator.storage.getDirectory().toDart;
      await storageRoot.removeEntry(
        rootDirName,
        web.FileSystemRemoveOptions(recursive: true),
      ).toDart;
    } catch (e) {
      if (_isNotFound(e)) return;
      // Ignore browsers where OPFS is unavailable.
      if (_isUnsupportedOpfsError(e)) return;
      rethrow;
    }
  }

  static bool _isNotFound(Object error) {
    final text = error.toString();
    return text.contains('NotFoundError') || text.contains('not found');
  }

  static bool _isUnsupportedOpfsError(Object error) {
    final text = error.toString();
    return text.contains('NotSupportedError') ||
        text.contains('SecurityError') ||
        text.contains('TypeError') ||
        text.contains('is not a function');
  }

  Future<web.FileSystemDirectoryHandle?> _walkDirs(List<String> segments, {required bool create}) async {
    var current = _root;
    for (final seg in segments) {
      try {
        current = await current.getDirectoryHandle(
          seg,
          web.FileSystemGetDirectoryOptions(create: create),
        ).toDart;
      } catch (e) {
        if (!create && _isNotFound(e)) return null;
        rethrow;
      }
    }
    return current;
  }

  Future<web.File?> _file(String path) async {
    final normalized = normalizeWebStoragePath(path);
    final parts = normalized.substring(1).split('/');
    final dir = await _walkDirs(parts.sublist(0, parts.length - 1), create: false);
    if (dir == null) return null;
    try {
      final fileHandle = await dir.getFileHandle(
        parts.last,
        web.FileSystemGetFileOptions(create: false),
      ).toDart;
      return await fileHandle.getFile().toDart;
    } catch (e) {
      if (_isNotFound(e)) return null;
      rethrow;
    }
  }

  @override
  Future<Uint8List?> read(String path) async {
    final file = await _file(path);
    if (file == null) return null;
    final buffer = await file.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  }

  @override
  Future<int?> size(String path) async => (await _file(path))?.size;

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final normalized = normalizeWebStoragePath(path);
    final parts = normalized.substring(1).split('/');
    final dir = (await _walkDirs(parts.sublist(0, parts.length - 1), create: true))!;
    final fileHandle = await dir.getFileHandle(
      parts.last,
      web.FileSystemGetFileOptions(create: true),
    ).toDart;
    final writable = await fileHandle.createWritable().toDart;
    try {
      await writable.write(bytes.toJS).toDart;
      await writable.close().toDart;
    } catch (_) {
      try {
        await writable.abort().toDart;
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> delete(String path) async {
    final normalized = normalizeWebStoragePath(path);
    final parts = normalized.substring(1).split('/');
    final dir = await _walkDirs(parts.sublist(0, parts.length - 1), create: false);
    if (dir == null) return;
    try {
      await dir.removeEntry(parts.last).toDart;
    } catch (e) {
      if (_isNotFound(e)) return;
      rethrow;
    }
  }

  @override
  Future<List<String>> listKeys() async {
    final keys = <String>[];
    await _collectKeys(_root, '', keys);
    keys.sort();
    return keys;
  }

  Future<void> _collectKeys(web.FileSystemDirectoryHandle dir, String prefix, List<String> out) async {
    final iterator = (dir as _JsDirIterable).values();
    while (true) {
      final result = await iterator.next().toDart;
      if (result.done) break;
      final value = result.value;
      if (value == null) continue;
      final handle = value as web.FileSystemHandle;
      final name = handle.name;
      if (prefix.isEmpty && name == _probeFileName) continue;
      final fullPath = '$prefix/$name';
      if (handle.kind == 'directory') {
        await _collectKeys(handle as web.FileSystemDirectoryHandle, fullPath, out);
      } else if (handle.kind == 'file') {
        out.add(fullPath);
      }
    }
  }

  @override
  Future<void> clearAll() async {
    final topNames = <String>[];
    final iterator = (_root as _JsDirIterable).values();
    while (true) {
      final result = await iterator.next().toDart;
      if (result.done) break;
      final value = result.value;
      if (value == null) continue;
      topNames.add((value as web.FileSystemHandle).name);
    }
    for (final name in topNames) {
      try {
        await _root.removeEntry(
          name,
          web.FileSystemRemoveOptions(recursive: true),
        ).toDart;
      } catch (e) {
        if (!_isNotFound(e)) rethrow;
      }
    }
  }
}
