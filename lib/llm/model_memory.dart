import 'package:flutter/foundation.dart' show debugPrint;

import '../ai/device_memory.dart';

/// What a model service tells the coordinator about itself.
class ModelHandle {
  final String name;

  /// About how much memory the model holds while it is loaded, in megabytes (the size of its files times a factor for the kind of model).
  final int Function() residentMb;

  /// Whether the model is in memory now.
  final bool Function() isLoaded;

  /// Whether nothing is using the model right now (a model that is answering is never let go).
  final bool Function() isIdle;

  /// Lets go of the model; it is loaded again when it is next asked.
  final Future<void> Function() unload;

  ModelHandle({required this.name, required this.residentMb, required this.isLoaded, required this.isIdle, required this.unload});
}

/// Keeps the models that are in memory at the same time within what the device can spare. Each model service registers a [ModelHandle]
/// and calls [reserve] before it loads; if the models that are loaded already and the new one would not fit, the idle ones are let go,
/// the biggest first, until they do. A model that is in use is never let go: if it still does not fit, the model loads anyway (a slow
/// or killed app is worse than a late answer, and the system's own memory warning still comes) and the log says so.
class ModelMemoryCoordinator {
  /// How much of the usable memory the models may hold together: the rest is for the app, the pictures and the system.
  static const budgetShare = 0.7;

  final Future<int?> Function() _usable;
  final List<ModelHandle> _handles = [];
  int? _budgetMb;
  bool _budgetKnown = false;

  /// [usable]: the memory the device can spare for the app, in megabytes (null: not known, nothing is held back).
  ModelMemoryCoordinator({Future<int?> Function()? usable}) : _usable = usable ?? usableRamMb;

  List<ModelHandle> get handles => List.unmodifiable(_handles);

  void register(ModelHandle handle) {
    if (!_handles.contains(handle)) _handles.add(handle);
  }

  void unregister(ModelHandle handle) => _handles.remove(handle);

  /// The memory all the models together may hold, in megabytes; null when the device's memory is not known.
  Future<int?> budgetMb() async {
    if (!_budgetKnown) {
      final usable = await _usable();
      _budgetMb = usable == null ? null : (usable * budgetShare).round();
      _budgetKnown = true;
    }
    return _budgetMb;
  }

  /// The models in memory now, in megabytes.
  int get loadedMb => _handles.where((h) => h.isLoaded()).fold(0, (sum, h) => sum + h.residentMb());

  /// Makes room for [handle] to load [mb] megabytes: lets go of idle models, the biggest first, until the models in memory and the new one
  /// fit the budget.
  Future<void> reserve(ModelHandle handle, int mb) async {
    final budget = await budgetMb();
    if (budget == null) return;
    int others() => _handles.where((h) => h != handle && h.isLoaded()).fold(0, (sum, h) => sum + h.residentMb());
    var used = others();
    if (used + mb <= budget) return;
    final idle = _handles.where((h) => h != handle && h.isLoaded() && h.isIdle()).toList()..sort((a, b) => b.residentMb().compareTo(a.residentMb()));
    for (final h in idle) {
      if (used + mb <= budget) break;
      debugPrint('models: ${h.name} let go to make room for ${handle.name} (${h.residentMb()} MB of $budget MB)');
      await _letGo(h);
      used = others();
    }
    if (used + mb > budget) {
      debugPrint('models: ${handle.name} ($mb MB) loads over the budget: $used MB are in use of $budget MB');
    }
  }

  /// The system is short of memory: every model that is not in use is let go.
  Future<void> onMemoryPressure() async {
    for (final h in List.of(_handles)) {
      if (!h.isLoaded() || !h.isIdle()) continue;
      debugPrint('models: ${h.name} let go: the system is short of memory');
      await _letGo(h);
    }
  }

  Future<void> _letGo(ModelHandle h) async {
    try {
      await h.unload();
    } catch (e) {
      debugPrint('models: ${h.name} could not be let go: $e');
    }
  }
}
