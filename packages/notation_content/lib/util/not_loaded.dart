/// The content of a file is not there to be read just now (in a browser a file is loaded when it is first wanted), or what came back
/// was not the file. Not a `FileSystemException` on purpose: whoever catches those would take it for a file that is missing or empty.
class ContentNotLoadedError extends Error {
  final String path;
  final String reason;

  /// The store does not have the file at all: it is missing, not late. Waiting does not help.
  final bool gone;
  ContentNotLoadedError(this.path, [this.reason = 'it is not loaded', this.gone = false]);

  @override
  String toString() => 'The file $path cannot be read: $reason';
}
