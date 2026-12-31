import 'dart:async';

/// What a [RepoChange] is about.
enum RepoKind { note, folder, task, event, card, tag, reminder, bookmark, audio, graph, setting, property }

/// Something was written to the library: a [kind] of thing and the [ids] of what changed (empty: not known, or too many to list).
class RepoChange {
  final RepoKind kind;
  final Set<String> ids;

  const RepoChange(this.kind, [this.ids = const {}]);

  @override
  String toString() => 'RepoChange($kind, $ids)';
}

/// The one place where every write to the library is told, after it is committed: the repositories call [announce] from their write
/// methods, and so do the writers that go around them (the sync between devices, imports). Screens that show a list listen through a
/// [LiveQuery] and read again only when a change they care about comes in.
class RepoChanges {
  RepoChanges();

  /// The hub the app (and its repositories) use unless they are given another.
  static final RepoChanges shared = RepoChanges();

  final StreamController<RepoChange> _controller = StreamController<RepoChange>.broadcast(sync: true);

  Stream<RepoChange> get stream => _controller.stream;

  /// Tells the listeners that everything may have changed (an agent ran, a restore, something that does not say what it touched).
  void announceAll() {
    for (final kind in RepoKind.values) {
      announce(kind);
    }
  }

  /// Tells the listeners that [kind] changed ([ids]: which ones, if known). Call it after the write is committed, never inside a transaction.
  void announce(RepoKind kind, [Iterable<String> ids = const []]) {
    if (_controller.isClosed) return;
    _controller.add(RepoChange(kind, ids.isEmpty ? const {} : Set.unmodifiable(ids)));
  }
}

final _masteryChangedElsewhere = StreamController<void>.broadcast();

/// Fires when mastery evidence was changed by something else than a `MasteryRepository` (a sync, deleting a note).
Stream<void> get masteryChangedElsewhereStream => _masteryChangedElsewhere.stream;

/// Says that evidence was changed by something else than a `MasteryRepository` (a sync), so that what shows it looks again.
void masteryChangedElsewhere() => _masteryChangedElsewhere.add(null);

final _noteLockChanged = StreamController<String>.broadcast(sync: true);

/// Fires, at once, with the id of a note that is being locked or put away, or whose lock was taken off: whoever holds something of its
/// content in memory lets it go now.
Stream<String> get noteLockChangedStream => _noteLockChanged.stream;

/// Says that the lock of note [id] changes (see [noteLockChangedStream]).
void noteLockChanged(String id) => _noteLockChanged.add(id);
