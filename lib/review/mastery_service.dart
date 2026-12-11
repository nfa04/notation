import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import 'mastery.dart';
import 'mastery_repository.dart';

/// Holds the [MasteryIndex] that the graph, the plans and the Learning hub read, and makes it again when the cards or the evidence log
/// change (a short moment after the last change: a review session answers cards one after the other).
///
/// Listen to it for the moment the index is new; until the first one is made, [index] is [MasteryIndex.empty].
class MasteryService extends ChangeNotifier {
  final CardRepository? cards;
  final MasteryRepository? log;

  /// How long to wait after a change before reading again.
  final Duration delay;

  MasteryIndex _index = MasteryIndex.empty;
  final List<StreamSubscription<void>> _subs = [];
  Timer? _timer;
  bool _building = false, _again = false, _disposed = false;

  MasteryService({this.cards, this.log, this.delay = const Duration(milliseconds: 400)}) {
    for (final s in [cards?.changes, log?.changes]) {
      if (s != null) _subs.add(s.listen((_) => _soon()));
    }
    if (cards != null || log != null) unawaited(refresh());
  }

  /// What is known as of the last time it was read.
  MasteryIndex get index => _index;

  /// Whether there is anything that can give evidence.
  bool get enabled => cards != null || log != null;

  void _soon() {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(refresh()));
  }

  /// Reads the cards and the log and makes the index again (at once; a change that comes while it is being read makes it run once more).
  Future<void> refresh() async {
    if (_disposed) return;
    if (_building) {
      _again = true;
      return;
    }
    _building = true;
    try {
      do {
        _again = false;
        final c = await cards?.all() ?? const <ReviewCard>[];
        final l = await log?.all() ?? const <MasteryEntry>[];
        final meta = await cards?.learning.allCardMeta();
        if (_disposed) return;
        _index = MasteryIndex.of(c, l, suspended: {for (final m in meta?.values ?? const <CardMeta>[]) if (m.suspended) m.cardId});
        notifyListeners();
      } while (_again && !_disposed);
    } catch (_) {
      // (a library that cannot be read keeps the index it had)
    } finally {
      _building = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}
