import 'package:flutter/foundation.dart';

/// A hybrid logical clock for ordering the versions of notes, folders, graphs and settings between devices.
///
/// A version is one integer: the time in milliseconds times 2048, plus a counter (0..2047). It fits the `version` integers the sync always
/// used, sorts as a number, and for a device with a right clock it is the time of the edit (times 2048). Two rules keep it useful when the
/// clocks are not right:
///  - **tick** (a change made here): the time part is the clock of this device, but never behind the version the thing already had - if it is
///    not ahead, the counter is counted up. So an edit made after another is always later, also when the clock was set back;
///  - **receive** (a version taken from another device): the version of the thing becomes the one that came; the next change made here is
///    later than it (the tick above).
///
/// What a clock that is far ahead cannot do is drag everything with it: a version more than [maxSkew] ahead of this device's clock is not
/// built on (a change made here counts from [maxSkew] ahead of the clock at most - what the lineage of the notes says of what grew from what
/// still orders it after the stray version, see `SyncNote.knows`), and it is logged.
///
/// The tiebreak of two equal versions is the device id, at the place where the two are compared (`SyncLibrary.plan`): it is not part of the
/// number, so that the number stays a plain `int` that old devices can read as the time (the time part is what they are sent, see [ms]).
///
/// The number stays below 2^53 until the year 2109, so a browser build to JavaScript (where an `int` is a double, whole only to 2^53, and
/// `<<`, `>>` and `&` cut to 32 bits) holds it whole too: it is only ever multiplied, divided and taken the rest of, never shifted or masked.
/// A counter that runs past 2047 within one millisecond carries into the time part (a version a millisecond later), which keeps the order.
class Hlc {
  Hlc._();

  /// How many versions one millisecond holds.
  static const perMs = 2048;
  static const counterMax = perMs - 1;

  /// How far ahead of this device's clock a version can be before it is not built on.
  static const maxSkew = Duration(hours: 24);

  /// The clock of this device in milliseconds; a test sets its own.
  @visibleForTesting
  static int Function() wall = () => DateTime.now().millisecondsSinceEpoch;

  /// Where the clock is told of a version that is too far ahead.
  @visibleForTesting
  static void Function(String message) log = (m) => debugPrint(m);

  /// The version of a thing last changed at the time [ms] (what a device that has no clock of this kind is taken to have).
  static int fromMs(int ms) => ms * perMs;

  /// Below this a number is a time in milliseconds (before 1972 as an [Hlc] version it would be), above it a version: what the sync kept
  /// before the clock existed is read as versions of those times (the lists of ancestors in `sync_lineage`; the other tables are moved by
  /// the migration).
  static const _firstVersion = 4398046511104; // 2^42 (written out: a shift past 32 bits is wrong in JavaScript)

  /// [number] as a version, whether it was kept as a time in milliseconds or as a version.
  static int norm(int number) => number < _firstVersion ? fromMs(number) : number;

  /// The time part of [hlc], in milliseconds: what a device that knows only times is told.
  static int ms(int hlc) => hlc ~/ perMs;

  static int counter(int hlc) => hlc % perMs;

  /// The version of a change made now to a thing that had [previous] (0 or null: none).
  static int tick(int? previous, {int? now}) {
    final t = now ?? wall();
    final built = _buildable(previous ?? 0, t);
    final fresh = fromMs(t);
    return built + 1 > fresh ? built + 1 : fresh;
  }

  /// The version a thing has after the version [remote] was taken for it, when it had [local]: the later of the two.
  static int receive(int? local, int remote) => (local ?? 0) > remote ? local! : remote;

  /// [previous] as far as it is built on at the time [now]: a version more than [maxSkew] ahead counts as that far ahead.
  static int _buildable(int previous, int now) {
    final limit = fromMs(now + maxSkew.inMilliseconds) + counterMax;
    if (previous <= limit) return previous;
    log('[sync] a version from ${DateTime.fromMillisecondsSinceEpoch(ms(previous))} is more than ${maxSkew.inHours} h ahead of this device\'s clock: a change made here counts from ${maxSkew.inHours} h ahead of it');
    return limit;
  }

  /// The version of the same time and counter as [hlc] but no later than [maxSkew] ahead of [now]: for comparing versions that came from a device
  /// whose clock is not right (both are cut at the same place, so a stray one does not win by the amount it is out).
  static int clamped(int hlc, {int? now}) {
    final limit = fromMs((now ?? wall()) + maxSkew.inMilliseconds) + counterMax;
    return hlc > limit ? limit : hlc;
  }

  /// Which of two versions is the later (negative, zero, positive as [Comparable]); versions far beyond the clock count as [clamped].
  static int compare(int a, int b, {int? now}) {
    final t = now ?? wall();
    return clamped(a, now: t).compareTo(clamped(b, now: t));
  }
}
