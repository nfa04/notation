import 'dart:io';
import 'dart:typed_data';

/// Active storage backend name (`'disk'` on native platforms).
String get webStorageBackendName => 'disk';

/// Nothing to set up: this platform has real files.
void installWebFiles() {}

/// Nothing to keep: the files are on the disk.
Future<void> keepWebFiles(Object db) async {}

/// Nothing to read: the file is on the disk.
Future<void> ensureWebFile(String path) async {}

/// The files are on the disk: nothing to hold.
Future<void Function()> holdWebFiles(Iterable<String> paths) async => () {};

/// Nothing to let go of.
Future<void> releaseWebFile(String path) async {}

/// Only the web has files that are not on a disk.
Future<Uint8List> webFileBytes(String path) async => File(path).readAsBytes();
