import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:notation_content/util/not_loaded.dart';

/// A file system in memory whose files can be there by name and size only, their content fetched ([reader]) when it is first
/// wanted. The rule everywhere: a file that is not loaded is never taken for an empty or a missing one.
///
/// * The asynchronous reads (and copy, rename, append, open) load the file first.
/// * The synchronous reads cannot: they throw [ContentNotLoadedError] and start the load, so that a later try finds it. Never empty bytes.
/// * What comes back from [reader] has to have the size that was announced, or it is an error too.
/// * [trim] lets the content of the files used longest ago go again, down to [budget] bytes, only those [mayEvict] says are kept
///   elsewhere as they are, and never one being read, held ([hold]) or ever opened with a handle.
///
/// Nothing here needs a browser: `web_files_web.dart` puts it over the store of the browser.
class LazyFileSystem extends ForwardingFileSystem {
  LazyFileSystem(MemoryFileSystem super.memory, {this.budget = 150 * 1024 * 1024});

  /// How many bytes of loaded files are kept before [trim] lets some go.
  int budget;

  /// The content of a file that was announced with [addUnloaded].
  Future<Uint8List?> Function(String path)? reader;

  /// Whether what [path] holds now is safely kept elsewhere, so that it may be dropped from memory. Nothing is, when not set.
  bool Function(String path)? mayEvict;

  /// Which files count against [budget] (all, when not set): those that can never be let go would only push the others out.
  bool Function(String path)? counts;

  /// Told when a file has been loaded.
  void Function(String path)? onLoaded;

  /// Told about every read that failed (also those that nobody sees, because a caller swallowed the error).
  void Function(ContentNotLoadedError error)? onFailure;

  /// The files that are not loaded, with their size (null: not known, then the content is taken as it comes).
  final _unloaded = <String, int?>{};

  /// Counts the writes of each file, so that a write is seen even when it changes neither the size nor the time.
  final _generation = <String, int>{};
  final _pins = <String, int>{};

  /// Announced files the store turned out not to have.
  final _gone = <String>{};
  final _handled = <String>{};
  final _loading = <String, Future<void>>{};

  /// The loaded files that were read or written here with their size then, the one used longest ago first, and the sum of the sizes.
  final _recent = <String, int>{};
  var _total = 0;

  String keyOf(String path) => delegate.path.normalize(delegate.path.absolute(path));

  bool isLoaded(String path) => !_unloaded.containsKey(keyOf(path));

  int _sizeOfKey(String key) => _unloaded.containsKey(key) ? _unloaded[key] ?? 0 : delegate.file(key).lengthSync();

  /// Changes whenever the file does; loading and letting go do not change it (where the size was known).
  int signature(String path) {
    final key = keyOf(path);
    return Object.hash(_sizeOfKey(key), delegate.file(key).lastModifiedSync().microsecondsSinceEpoch, _generation[key] ?? 0);
  }

  /// Announces the file at [path], of [size] bytes, without its content (also: the content it has here is out of date).
  void addUnloaded(String path, int? size) {
    final key = keyOf(path);
    final file = delegate.file(key);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(const []);
    _unloaded[key] = size;
    _gone.remove(key);
    _generation[key] = (_generation[key] ?? 0) + 1;
    _drop(key);
  }

  ContentNotLoadedError _fail(String key, String reason, {bool gone = false}) {
    final error = ContentNotLoadedError(key, reason, gone);
    onFailure?.call(error);
    return error;
  }

  /// Makes sure [path] has its content here. Two askers of one file share the fetch; files do not wait for each other.
  Future<void> load(String path) async {
    final key = keyOf(path);
    for (var tries = 0; _unloaded.containsKey(key); tries++) {
      if (tries == 3) throw _fail(key, 'it keeps changing while it is read');
      // (the body in braces: a value returned from whenComplete is waited for, and remove gives back this very future)
      await (_loading[key] ??= _fetch(key).whenComplete(() {
        _loading.remove(key);
      }));
    }
    _touch(key);
  }

  Future<void> _fetch(String key) async {
    final generation = _generation[key];
    final size = _unloaded[key];
    final bytes = await _read(key, size);
    // (written, deleted or announced anew meanwhile: what was read is not the file any more)
    if (!_unloaded.containsKey(key) || _generation[key] != generation) return;
    final file = delegate.file(key);
    final changed = file.lastModifiedSync();
    file.writeAsBytesSync(bytes);
    file.setLastModifiedSync(changed);
    _unloaded.remove(key);
    _touch(key);
    onLoaded?.call(key);
  }

  Future<Uint8List> _read(String key, int? size) async {
    final Uint8List? bytes;
    try {
      bytes = await reader?.call(key);
    } catch (e) {
      throw _fail(key, 'reading it failed ($e)');
    }
    if (bytes == null) {
      _gone.add(key);
      throw _fail(key, 'it is not in the store', gone: true);
    }
    _gone.remove(key);
    if (size != null && bytes.length != size) throw _fail(key, 'it has ${bytes.length} bytes, not the $size expected');
    return bytes;
  }

  /// The content of [path], without keeping it here when it was not.
  Future<Uint8List> readThrough(String path) async {
    final key = keyOf(path);
    if (!_unloaded.containsKey(key)) return delegate.file(key).readAsBytes();
    return _read(key, _unloaded[key]);
  }

  /// Loads [paths] and keeps them loaded until the returned function is called. One that cannot be loaded is left as it is (the
  /// failure is told to [onFailure]).
  Future<void Function()> hold(Iterable<String> paths) async {
    final keys = [for (final path in paths) keyOf(path)];
    keys.forEach(_pin);
    await Future.wait([
      for (final key in keys)
        load(key).catchError((Object _) {}, test: (e) => e is ContentNotLoadedError),
    ]);
    var released = false;
    return () {
      if (released) return;
      released = true;
      keys.forEach(_unpin);
      trim();
    };
  }

  void _pin(String key) => _pins[key] = (_pins[key] ?? 0) + 1;

  void _unpin(String key) {
    final left = (_pins[key] ?? 1) - 1;
    left <= 0 ? _pins.remove(key) : _pins[key] = left;
  }

  void _touch(String key) {
    _drop(key);
    final file = delegate.file(key);
    if (!file.existsSync() || !(counts?.call(key) ?? true)) return;
    _total += _recent[key] = file.lengthSync();
  }

  void _drop(String key) => _total -= _recent.remove(key) ?? 0;

  void _wrote(String key) {
    _unloaded.remove(key);
    _gone.remove(key);
    _generation[key] = (_generation[key] ?? 0) + 1;
    _touch(key);
  }

  void _forget(String key) {
    _unloaded.remove(key);
    _gone.remove(key);
    _drop(key);
    _handled.remove(key);
    _generation[key] = (_generation[key] ?? 0) + 1;
  }

  List<String> _under(String directory) {
    final key = keyOf(directory);
    return [for (final k in {..._unloaded.keys, ..._recent.keys}) if (delegate.path.isWithin(key, k)) k];
  }

  /// Lets content go until the loaded files are within [budget]. The one used last stays.
  void trim() {
    if (_total <= budget) return;
    final keys = _recent.keys.toList();
    for (final key in keys.take(keys.length - 1)) {
      if (_total <= budget) return;
      unload(key);
    }
  }

  /// Drops the content of [path] if it may be; whether it was.
  bool unload(String path) {
    final key = keyOf(path);
    if (_unloaded.containsKey(key) || _pins.containsKey(key) || _handled.contains(key) || !(mayEvict?.call(key) ?? false)) return false;
    final file = delegate.file(key);
    if (!file.existsSync()) return false;
    final size = file.lengthSync();
    final changed = file.lastModifiedSync();
    file.writeAsBytesSync(const []);
    file.setLastModifiedSync(changed); // (the signature stays: nothing changed)
    _unloaded[key] = size;
    _drop(key);
    return true;
  }

  /// Runs [body] with the content of [key] here and kept here.
  Future<T> _withContent<T>(String key, Future<T> Function() body) async {
    _pin(key);
    try {
      await load(key);
      return await body();
    } finally {
      _unpin(key);
      trim();
    }
  }

  /// For what reads the content at once: throws when it is not there, and fetches it for the next try.
  void _need(String key) {
    if (!_unloaded.containsKey(key)) {
      _touch(key);
      return;
    }
    unawaited(load(key).catchError((Object _) {}, test: (e) => e is ContentNotLoadedError));
    // (a file the store did not have the last time is still looked for, but said to be missing)
    throw _gone.contains(key) ? _fail(key, 'it is not in the store', gone: true) : _fail(key, 'it is not loaded yet');
  }

  @override
  File file(dynamic path) => _LazyFile(this, delegate.file(path));

  @override
  Directory directory(dynamic path) => _LazyDirectory(this, delegate.directory(path));

  @override
  Directory get currentDirectory => directory(delegate.currentDirectory.path);

  @override
  Directory get systemTempDirectory => directory(delegate.systemTempDirectory.path);

  @override
  Future<io.FileStat> stat(String path) async => _sized(path, await delegate.stat(path));

  @override
  io.FileStat statSync(String path) => _sized(path, delegate.statSync(path));

  io.FileStat _sized(String path, io.FileStat stat) {
    if (stat.type != io.FileSystemEntityType.file || isLoaded(path)) return stat;
    return _SizedStat(stat, _unloaded[keyOf(path)] ?? 0);
  }
}

class _SizedStat implements io.FileStat {
  final io.FileStat _of;
  @override
  final int size;
  _SizedStat(this._of, this.size);

  @override
  DateTime get accessed => _of.accessed;
  @override
  DateTime get changed => _of.changed;
  @override
  DateTime get modified => _of.modified;
  @override
  int get mode => _of.mode;
  @override
  io.FileSystemEntityType get type => _of.type;
  @override
  String modeString() => _of.modeString();
}

mixin _LazyEntity<T extends FileSystemEntity, D extends io.FileSystemEntity> on ForwardingFileSystemEntity<T, D> {
  LazyFileSystem get fs;

  @override
  FileSystem get fileSystem => fs;

  @override
  File wrapFile(io.File delegate) => _LazyFile(fs, delegate as File);

  @override
  Directory wrapDirectory(io.Directory delegate) => _LazyDirectory(fs, delegate as Directory);

  @override
  Link wrapLink(io.Link delegate) => delegate as Link; // (the app makes no links in a browser)
}

class _LazyDirectory extends ForwardingFileSystemEntity<Directory, io.Directory> with ForwardingDirectory<Directory>, _LazyEntity<Directory, io.Directory> {
  @override
  final LazyFileSystem fs;
  @override
  final Directory delegate;
  _LazyDirectory(this.fs, this.delegate);

  @override
  Directory wrap(io.Directory delegate) => wrapDirectory(delegate);

  String _child(String name) => fs.path.join(path, name);

  @override
  Directory childDirectory(String basename) => fs.directory(_child(basename));

  @override
  File childFile(String basename) => fs.file(_child(basename));

  @override
  Link childLink(String basename) => fs.link(_child(basename));

  @override
  Future<Directory> delete({bool recursive = false}) async {
    final under = fs._under(path);
    await delegate.delete(recursive: recursive);
    under.forEach(fs._forget);
    return this;
  }

  @override
  void deleteSync({bool recursive = false}) {
    final under = fs._under(path);
    delegate.deleteSync(recursive: recursive);
    under.forEach(fs._forget);
  }

  /// (the store keeps files by their path: each file under the folder is loaded before it moves)
  @override
  Future<Directory> rename(String newPath) async {
    final under = fs._under(path);
    under.forEach(fs._pin);
    try {
      await Future.wait([for (final key in under) fs.load(key)]);
      return _moved(under, newPath, await delegate.rename(newPath));
    } finally {
      under.forEach(fs._unpin);
    }
  }

  @override
  Directory renameSync(String newPath) {
    final under = fs._under(path);
    under.forEach(fs._need);
    return _moved(under, newPath, delegate.renameSync(newPath));
  }

  Directory _moved(List<String> under, String newPath, io.Directory moved) {
    for (final key in under) {
      fs._forget(key);
      fs._wrote(fs.keyOf(fs.path.join(newPath, fs.path.relative(key, from: fs.keyOf(path)))));
    }
    return wrapDirectory(moved);
  }
}

class _LazyFile extends ForwardingFileSystemEntity<File, io.File> with ForwardingFile, _LazyEntity<File, io.File> {
  @override
  final LazyFileSystem fs;
  @override
  final File delegate;
  _LazyFile(this.fs, this.delegate);

  @override
  ForwardingFile wrap(io.File delegate) => _LazyFile(fs, delegate as File);

  String get _key => fs.keyOf(path);

  static bool _appends(io.FileMode mode) => mode == io.FileMode.append || mode == io.FileMode.writeOnlyAppend;
  static bool _replaces(io.FileMode mode) => mode == io.FileMode.write || mode == io.FileMode.writeOnly;

  @override
  Future<int> length() async => fs.isLoaded(path) ? delegate.length() : lengthSync();

  @override
  int lengthSync() => fs.isLoaded(path) ? delegate.lengthSync() : fs._unloaded[_key] ?? 0;

  @override
  Future<io.FileStat> stat() async => fs._sized(path, await delegate.stat());

  @override
  io.FileStat statSync() => fs._sized(path, delegate.statSync());

  @override
  Future<Uint8List> readAsBytes() => fs._withContent(_key, delegate.readAsBytes);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => fs._withContent(_key, () => delegate.readAsString(encoding: encoding));

  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) => fs._withContent(_key, () => delegate.readAsLines(encoding: encoding));

  @override
  Uint8List readAsBytesSync() {
    fs._need(_key);
    return delegate.readAsBytesSync();
  }

  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    fs._need(_key);
    return delegate.readAsStringSync(encoding: encoding);
  }

  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) {
    fs._need(_key);
    return delegate.readAsLinesSync(encoding: encoding);
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    final key = _key;
    fs._pin(key);
    try {
      await fs.load(key);
      yield* delegate.openRead(start, end);
    } finally {
      fs._unpin(key);
    }
  }

  @override
  Future<io.RandomAccessFile> open({io.FileMode mode = io.FileMode.read}) async {
    final key = _key;
    if (!_replaces(mode)) await fs.load(key);
    fs._handled.add(key); // (a handle reads and writes the file itself: it stays loaded)
    if (mode != io.FileMode.read) fs._wrote(key);
    return delegate.open(mode: mode);
  }

  @override
  io.RandomAccessFile openSync({io.FileMode mode = io.FileMode.read}) {
    final key = _key;
    if (!_replaces(mode)) fs._need(key);
    fs._handled.add(key);
    if (mode != io.FileMode.read) fs._wrote(key);
    return delegate.openSync(mode: mode);
  }

  @override
  io.IOSink openWrite({io.FileMode mode = io.FileMode.write, Encoding encoding = utf8}) {
    final key = _key;
    if (_appends(mode)) fs._need(key);
    fs._handled.add(key);
    fs._wrote(key);
    return delegate.openWrite(mode: mode, encoding: encoding);
  }

  @override
  Future<File> writeAsBytes(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) async {
    final key = _key;
    if (_appends(mode)) await fs.load(key);
    writeAsBytesSync(bytes, mode: mode, flush: flush);
    return this;
  }

  @override
  void writeAsBytesSync(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) {
    final key = _key;
    if (_appends(mode)) fs._need(key);
    delegate.writeAsBytesSync(bytes, mode: mode, flush: flush);
    fs._wrote(key);
  }

  @override
  Future<File> writeAsString(String contents, {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytes(encoding.encode(contents), mode: mode, flush: flush);

  @override
  void writeAsStringSync(String contents, {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(contents), mode: mode, flush: flush);

  @override
  Future<File> copy(String newPath) => fs._withContent(_key, () async {
        final made = await delegate.copy(newPath);
        fs._wrote(fs.keyOf(newPath));
        return wrap(made);
      });

  @override
  File copySync(String newPath) {
    fs._need(_key);
    final made = delegate.copySync(newPath);
    fs._wrote(fs.keyOf(newPath));
    return wrap(made);
  }

  @override
  Future<File> rename(String newPath) => fs._withContent(_key, () async => renameSync(newPath));

  @override
  File renameSync(String newPath) {
    final from = _key;
    fs._need(from);
    final moved = delegate.renameSync(newPath);
    fs._forget(from);
    fs._wrote(fs.keyOf(newPath));
    return wrap(moved);
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    deleteSync(recursive: recursive);
    return this;
  }

  @override
  void deleteSync({bool recursive = false}) {
    final key = _key;
    delegate.deleteSync(recursive: recursive);
    fs._forget(key);
  }
}
