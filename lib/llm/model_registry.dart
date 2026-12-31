import 'package:flutter/foundation.dart' show debugPrint;

import 'model_memory.dart';

/// Metadata and lifecycle hooks for one downloadable on-device model registered in [ModelRegistry].
class ModelEntry {
  final String id;
  final String displayName;
  final bool Function() isInstalled;
  final int Function() diskBytes;
  final int Function() estimatedMemoryBytes;
  final Future<void> Function() unload;

  const ModelEntry({
    required this.id,
    required this.displayName,
    required this.isInstalled,
    required this.diskBytes,
    required this.estimatedMemoryBytes,
    required this.unload,
  });
}

/// Central catalog of Notation's downloadable local AI models, exposing installation status,
/// disk usage, and coordinated unloading alongside [ModelMemoryCoordinator].
class ModelRegistry {
  final ModelMemoryCoordinator? memory;
  final List<ModelEntry> _entries = [];

  ModelRegistry({this.memory, Iterable<ModelEntry> entries = const []}) {
    for (final e in entries) {
      register(e);
    }
  }

  /// All registered model entries in registration order.
  List<ModelEntry> get entries => List.unmodifiable(_entries);

  /// Entries currently reporting [ModelEntry.isInstalled] == true.
  List<ModelEntry> get installed => [for (final e in _entries) if (e.isInstalled()) e];

  /// Registers [entry], replacing any existing entry with the same [ModelEntry.id].
  void register(ModelEntry entry) {
    _entries.removeWhere((e) => e.id == entry.id);
    _entries.add(entry);
  }

  /// Approximate combined disk footprint in bytes across all installed models.
  int totalDiskBytes() => installed.fold<int>(0, (sum, e) => sum + e.diskBytes());

  /// Requests every registered model to unload from memory, isolating individual failures.
  Future<void> unloadAll() async {
    for (final e in List.of(_entries)) {
      try {
        await e.unload();
      } catch (err) {
        debugPrint('models: ${e.displayName} could not be unloaded: $err');
      }
    }
  }
}
