import 'dart:async';

import 'repo_changes.dart';
import 'settings_repository.dart';

/// A typed, HLC-versioned collection of entities stored under a single [prefix] in [SettingsRepository].
///
/// Deletions are persisted as empty-string tombstones (`''`) so deletions propagate across device sync instead of
/// being resurrected by another device holding an older value.
class SyncedCollection<T> {
  final SettingsRepository settings;
  final String prefix;
  final String Function(T item) encode;
  final T? Function(String id, String raw) decode;
  final String? repoChangeId;

  SyncedCollection({
    required this.settings,
    required this.prefix,
    required this.encode,
    required this.decode,
    this.repoChangeId,
  });

  final _changes = StreamController<void>.broadcast();

  /// Fires after an item in this collection is saved or deleted locally.
  Stream<void> get changes => _changes.stream;

  /// Fires when an item under [prefix] is updated by device sync or announced externally.
  Stream<String> get changedBySync => settings.watchPrefix(prefix);

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
    final changeId = repoChangeId;
    if (changeId != null) RepoChanges.shared.announce(RepoKind.setting, [changeId]);
  }

  /// Every live (non-tombstoned, validly decoded) item in this collection.
  Future<List<T>> all() async {
    final values = await settings.withPrefix(prefix);
    final out = <T>[];
    for (final entry in values.entries) {
      if (entry.value.isEmpty) continue;
      final id = entry.key.substring(prefix.length);
      final item = decode(id, entry.value);
      if (item != null) out.add(item);
    }
    return out;
  }

  Future<T?> get(String id) async {
    final raw = await settings.get('$prefix$id');
    if (raw == null || raw.isEmpty) return null;
    return decode(id, raw);
  }

  Future<void> put(String id, T item) async {
    await settings.set('$prefix$id', encode(item));
    _notify();
  }

  /// Writes an empty-string tombstone so the deletion syncs across devices.
  Future<void> delete(String id) async {
    await settings.set('$prefix$id', '');
    _notify();
  }
}
