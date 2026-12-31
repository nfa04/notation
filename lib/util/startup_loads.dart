import 'dart:async';

/// One part of what is loaded after the first frame: whether it is there, and when it will be.
class Loaded {
  final _completer = Completer<void>();

  Future<void> get done => _completer.future;

  bool get isDone => _completer.isCompleted;

  void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// What is still being loaded after the first frame (see `runDeferredStart`). Until a part is there, the services in it look like ones
/// that are off or empty: what shows them or acts on them waits for the part.
class StartupLoads {
  /// What an open note uses: the handwriting and formula readers, the chat model and the extensions.
  final editor = Loaded();

  /// Everything that comes from files and plugins on this device ([editor] included).
  final local = Loaded();

  /// What is in the system's keystore: the accounts of storages and models, the relay, the agent connection. A keystore may take long, or
  /// never answer.
  final keystore = Loaded();

  /// The automation rules are read and listening.
  final automations = Loaded();
}
