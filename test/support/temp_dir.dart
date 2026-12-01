import 'dart:io';

/// Takes a temporary folder of a test away. On Windows a file that something still holds open (a database that a test left open, a
/// library that has a file mapped) cannot be deleted - "being used by another process" - and that must not fail a test that has passed:
/// the runner is thrown away after the run. Elsewhere a failure to delete is still a failure.
Future<void> deleteTree(FileSystemEntity e) async {
  try {
    await e.delete(recursive: true);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
  }
}

void deleteTreeSync(FileSystemEntity e) {
  try {
    e.deleteSync(recursive: true);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
  }
}
