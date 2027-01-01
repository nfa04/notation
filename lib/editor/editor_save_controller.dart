import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Coordinates debounced save scheduling, sequential write chaining,
/// last-saved signature tracking, and retry backoff after failed saves.
class EditorSaveController {
  /// Backoff schedule in seconds for consecutive save failures.
  static const List<int> defaultRetryWaits = [3, 10, 30];

  Timer? timer;
  Future<void> chain = Future.value();
  int? lastSavedSignature;
  int failures = 0;

  /// Schedules [onFire] after [delay], cancelling any previous pending timer.
  void scheduleDebounce(Duration delay, VoidCallback onFire) {
    timer?.cancel();
    timer = Timer(delay, onFire);
  }

  /// Increments [failures] and schedules [onFire] according to [defaultRetryWaits].
  void scheduleRetry(VoidCallback onFire) {
    failures++;
    timer?.cancel();
    final seconds = defaultRetryWaits[math.min(failures, defaultRetryWaits.length) - 1];
    timer = Timer(Duration(seconds: seconds), onFire);
  }

  /// Records a successful save of [signature] and resets consecutive failures.
  void recordSuccess(int signature) {
    failures = 0;
    lastSavedSignature = signature;
  }

  /// Clears [lastSavedSignature] after a failed save so the next change retries.
  void recordFailure() {
    lastSavedSignature = null;
  }

  /// Serializes [work] onto [chain], continuing even if a prior step threw.
  Future<void> enqueue(Future<void> Function() work) {
    final next = chain.then((_) => work(), onError: (Object _) => work());
    chain = next.catchError((Object _) {});
    return next;
  }

  /// Cancels any active debounce or retry timer.
  void cancelTimers() {
    timer?.cancel();
    timer = null;
  }

  /// Cancels active timers when the owning editor is disposed.
  void dispose() {
    cancelTimers();
  }
}
