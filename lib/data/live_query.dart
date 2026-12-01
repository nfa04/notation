import 'dart:async';

import 'repo_changes.dart';

/// A query that reads again when the library changes under it. It runs [query] once on [start] and again, after a [debounce], when a
/// change that [relevant] accepts comes in: a burst of changes (a sync writing 500 notes) gives one run. Never two runs at once: a change
/// that comes in while one is running makes one more run after it. After [dispose] nothing runs and nothing is delivered.
class LiveQuery<T> {
  final Future<T> Function() query;
  final void Function(T value) onResult;
  final bool Function(RepoChange change) relevant;
  final Duration debounce;
  final RepoChanges hub;
  final void Function(Object error, StackTrace stack)? onError;

  LiveQuery({required this.query, required this.onResult, required this.relevant, RepoChanges? hub, this.debounce = const Duration(milliseconds: 150), this.onError})
      : hub = hub ?? RepoChanges.shared;

  /// A [relevant] that accepts changes of any of [kinds].
  static bool Function(RepoChange) ofKinds(Set<RepoKind> kinds) => (c) => kinds.contains(c.kind);

  StreamSubscription<RepoChange>? _sub;
  Timer? _timer;
  bool _running = false, _again = false, _disposed = false;

  bool get isDisposed => _disposed;

  /// Listens to the hub and runs the query once (unless [runNow] is false: the screen has its first result already).
  void start({bool runNow = true}) {
    if (_disposed || _sub != null) return;
    _sub = hub.stream.listen((c) {
      if (relevant(c)) refreshSoon();
    });
    if (runNow) refresh();
  }

  /// Runs the query after the debounce (a later call within it moves the run back).
  void refreshSoon() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(debounce, refresh);
  }

  /// Runs the query now (after the one that is running, if any).
  Future<void> refresh() async {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        try {
          final value = await query();
          if (_disposed) return;
          onResult(value);
        } catch (e, s) {
          if (_disposed) return;
          if (onError != null) {
            onError!(e, s);
          } else {
            Zone.current.handleUncaughtError(e, s);
          }
        }
      } while (_again && !_disposed);
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _sub?.cancel();
    _sub = null;
  }
}
