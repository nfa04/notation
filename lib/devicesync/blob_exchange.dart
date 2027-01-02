import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import 'package:notation_content/data/file_digest.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/util/apart.dart';

// These run on another isolate; they are functions of their own, not closures made in a method (a closure copies what its method
// captured: the whole session, with the library and the database).
Future<({Uint8List slim, List<NoteBlob> blobs})?> splitApart(Uint8List bytes) => runApart(() => _split(bytes));
Future<Uint8List> joinApart(Uint8List slim, Map<String, Uint8List> parts) => runApart(() => joinNoteFile(slim, parts));

({Uint8List slim, List<NoteBlob> blobs})? _split(Uint8List bytes) {
  try {
    return splitNoteFile(bytes);
  } catch (_) {
    return null; // not a note file (a sealed lock, say): it goes whole
  }
}

/// What the two devices say to each other about the big files of notes (PDFs, pictures, sounds), which a meeting sends once, by their
/// SHA-256, and only when the other device lacks them. Old devices do not know the words and are sent whole notes.
///
/// * `offer`: `{l: [[hash, length], ...], last: bool}` - the files the notes about to be sent need, at most [offerChunk] to a message.
/// * `need`: `{l: [hash, ...], last: bool}` - those of the offered files the answering device does not have (the ones it has are
///   the "have" of the answer: they are not named).
/// * `blob`: `{h: hash, d: base64}` pieces of at most [pieceSize] bytes, in order, of a file that was needed; `{h: hash, gone: true}`
///   when the file is not there any more (the note changed meanwhile: the note is left for the next meeting).
/// * a `note` message of a note that was split has `blobs: {name in the note file: {h: hash, n: length}}` and `bytes` is the note
///   file without those.
class BlobExchange {
  /// Notes of at least this size are looked at for big files (the same as in a cloud folder).
  static const splitMin = 256 * 1024;

  static const offerChunk = 500;
  static const pieceSize = 256 * 1024;

  /// Most files one meeting may offer, and the most one file may be: a device that offers more is not followed.
  static const maxOffered = 200000;
  static const maxBlobLength = 2 * 1024 * 1024 * 1024;

  static final _hex = RegExp(r'^[0-9a-f]{64}$');
  static bool isHash(Object? s) => s is String && _hex.hasMatch(s);
}

/// Where the files a meeting takes in wait until the notes that need them are whole, and how a device finds a file it has already.
///
/// A file is taken in as `<hash>.part`, checked against its hash when its last piece came, and only then renamed to `<hash>`: a cut
/// connection leaves no file that is half there under a name that counts. A checked file stays until the meeting ended well, so a
/// meeting that was cut goes on from there (the files that came count as "have" in the next one).
class BlobStore {
  final Future<Directory> Function() _support;
  BlobStore(this._support);

  // the hash of a local file by where it is, its length and its time: a file is hashed once while the app runs (LRU-capped)
  static const maxCachedHashes = 1024;
  static final Map<String, String> _hashes = {};

  static String? _cachedHash(String key) {
    final hash = _hashes.remove(key);
    if (hash != null) _hashes[key] = hash;
    return hash;
  }

  static void _cacheHash(String key, String hash) {
    _hashes.remove(key);
    _hashes[key] = hash;
    while (_hashes.length > maxCachedHashes) {
      _hashes.remove(_hashes.keys.first);
    }
  }

  /// The folders of the app that hold files a note file carries.
  static const folders = ['images', 'pdfs'];

  final Map<String, String> _found = {};
  final Map<String, int> _lengths = {};
  final Set<String> _used = {};

  Future<Directory> _stage() async => Directory(p.join((await _support()).path, 'sync_blobs'));

  /// Which of [offered] (hash -> length) are here: in a note's folders or already taken in.
  Future<Set<String>> have(Map<String, int> offered) async {
    final lengths = offered.values.toSet();
    final byLength = <int, List<String>>{};
    final out = <String>{};
    try {
      final stage = await _stage();
      if (await stage.exists()) {
        await for (final f in stage.list(followLinks: false)) {
          if (f is! File) continue;
          final name = p.basename(f.path);
          final len = offered[name];
          if (len != null && await f.length() == len) {
            out.add(name);
            _found[name] = f.path;
            _lengths[name] = len;
          }
        }
      }
      final support = (await _support()).path;
      for (final folder in folders) {
        final dir = Directory(p.join(support, folder));
        if (!await dir.exists()) continue;
        await for (final f in dir.list(followLinks: false)) {
          if (f is! File) continue;
          try {
            final len = await f.length();
            if (lengths.contains(len)) byLength.putIfAbsent(len, () => []).add(f.path);
          } on FileSystemException {
            continue;
          }
        }
      }
    } on FileSystemException catch (e) {
      debugPrint('blob search: $e');
    }
    final wanted = <int, Set<String>>{};
    for (final e in offered.entries) {
      if (!out.contains(e.key)) wanted.putIfAbsent(e.value, () => {}).add(e.key);
    }
    for (final e in byLength.entries) {
      final hashes = wanted[e.key];
      if (hashes == null) continue;
      for (final path in e.value) {
        try {
          final stat = await File(path).stat();
          final key = '$path|${stat.size}|${stat.modified.microsecondsSinceEpoch}';
          var hash = _cachedHash(key);
          if (hash == null) {
            hash = await sha256OfFile(path);
            _cacheHash(key, hash);
          }
          if (hashes.contains(hash)) {
            out.add(hash);
            _found[hash] = path;
            _lengths[hash] = e.key;
          }
        } on FileSystemException {
          continue;
        }
      }
    }
    return out;
  }

  /// The bytes of the file [hash] of [length] bytes, from where [have] found it; null when it is not there (or is not what it was).
  Future<Uint8List?> read(String hash, int length) async {
    var path = _found[hash];
    if (path == null) {
      final f = File(p.join((await _stage()).path, hash));
      if (await f.exists()) path = f.path;
    }
    if (path == null) return null;
    try {
      final bytes = await File(path).readAsBytes();
      if (bytes.length != length) return null;
      // (a file that came from a note's folders may have changed since it was looked at)
      if (await sha256Of(bytes) != hash) return null;
      _used.add(hash);
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  // ---- taking in

  final Map<String, IOSink> _open = {};
  final Map<String, int> _got = {};

  /// A piece of the file [hash], which is [length] bytes. When the last piece is in, the file is checked and kept; a file that is not
  /// what its hash says is thrown away and [StateError] is raised.
  Future<void> piece(String hash, int length, Uint8List data) async {
    if (length < 0 || length > BlobExchange.maxBlobLength) throw StateError('file too big');
    final got = (_got[hash] ?? 0) + data.length;
    if (got > length) throw StateError('file longer than offered');
    final stage = await _stage();
    if (!_open.containsKey(hash)) {
      await stage.create(recursive: true);
      final part = File(p.join(stage.path, '$hash.part'));
      if (await part.exists()) await part.delete();
      _open[hash] = part.openWrite();
    }
    _open[hash]!.add(data);
    _got[hash] = got;
    if (got < length) return;
    final sink = _open.remove(hash)!;
    _got.remove(hash);
    await sink.flush();
    await sink.close();
    final part = File(p.join(stage.path, '$hash.part'));
    final actual = await sha256OfFile(part.path);
    if (actual != hash) {
      await part.delete();
      throw StateError('a file does not match its hash');
    }
    await part.rename(p.join(stage.path, hash));
    _used.add(hash);
  }

  /// Drops the files that were being taken in and are not whole (the line was cut or the meeting failed).
  Future<void> abandonParts() async {
    for (final s in _open.values) {
      try {
        await s.close();
      } catch (_) {
        // closed already
      }
    }
    _open.clear();
    _got.clear();
    try {
      final stage = await _stage();
      if (!await stage.exists()) return;
      await for (final f in stage.list(followLinks: false)) {
        if (f is File && f.path.endsWith('.part')) await f.delete();
      }
    } on FileSystemException {
      // nothing to clean
    }
  }

  /// After a meeting that ended well: the files it took in have served (the notes hold them now).
  Future<void> finished() async {
    try {
      final stage = await _stage();
      for (final h in _used) {
        final f = File(p.join(stage.path, h));
        if (await f.exists()) await f.delete();
      }
      if (await stage.exists() && await stage.list().isEmpty) await stage.delete();
    } on FileSystemException {
      // left for the clean-up of old files
    }
    _used.clear();
  }

  /// Files that stayed in the waiting folder for more than a day (a meeting that was never taken up again).
  static Future<void> sweep(Directory support, {Duration olderThan = const Duration(days: 1), DateTime? now}) async {
    final stage = Directory(p.join(support.path, 'sync_blobs'));
    try {
      if (!await stage.exists()) return;
      final limit = (now ?? DateTime.now()).subtract(olderThan);
      await for (final f in stage.list(followLinks: false)) {
        if (f is File && (await f.stat()).modified.isBefore(limit)) await f.delete();
      }
    } on FileSystemException catch (e) {
      debugPrint('sync_blobs sweep: $e');
    }
  }
}

/// Splits [data] in the pieces the line carries.
Iterable<String> blobPieces(Uint8List data) sync* {
  for (var i = 0; i < data.length; i += BlobExchange.pieceSize) {
    yield base64.encode(Uint8List.sublistView(data, i, i + BlobExchange.pieceSize > data.length ? data.length : i + BlobExchange.pieceSize));
  }
}

/// The hash a split note file gives its part.
String hashOfBytes(Uint8List b) => sha256.convert(b).toString();
