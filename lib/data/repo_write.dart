import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'repo_changes.dart';

/// What a write changed, gathered while it runs and told once it is committed (see [RepoWrite]).
class Changes {
  Changes._(this._hub);

  final RepoChanges _hub;

  /// What to tell, in the order it was first said: a [RepoKind] or a callback.
  final _tell = <Object>[];
  final _ids = <RepoKind, Set<String>>{};

  /// The kinds of which not every id is known.
  final _unlisted = <RepoKind>{};

  /// [kind] changed ([ids]: which ones, if known). One [RepoChange] is told for each kind, however often it is added.
  void add(RepoKind kind, [Iterable<String> ids = const []]) {
    if (!_tell.contains(kind)) _tell.add(kind);
    if (ids.isEmpty) {
      _unlisted.add(kind);
    } else {
      (_ids[kind] ??= {}).addAll(ids);
    }
  }

  /// Runs [then] after the commit, for what listens somewhere else than [RepoChanges].
  void after(void Function() then) => _tell.add(then);

  void _flush() {
    for (final t in _tell) {
      if (t is RepoKind) {
        _hub.announce(t, _unlisted.contains(t) ? const [] : _ids[t]!);
      } else {
        (t as void Function())();
      }
    }
  }
}

/// The transaction a [RepoWrite.write] is in, for the writes called from inside it.
class _Write {
  final Database db;
  final Transaction txn;
  final Changes changes;
  bool open = true;

  _Write(this.db, this.txn, this.changes);
}

const _zoneKey = #repoWrite;

/// Writing to the library, with what changed told only after it is there.
extension RepoWrite on Database {
  _Write? get _outer {
    final w = Zone.current[_zoneKey];
    return w is _Write && w.open && identical(w.db, this) ? w : null;
  }

  /// Runs [action] in one transaction and then tells what it put into `changes`; nothing is told when it throws, as nothing was written.
  /// A [write] called from inside [action] (also by another repository of this database) joins the same transaction, and what it
  /// changed is told with the rest after the one commit.
  Future<T> write<T>(Future<T> Function(Transaction txn, Changes changes) action, {RepoChanges? hub}) async {
    final outer = _outer;
    if (outer != null) return action(outer.txn, outer.changes);
    final changes = Changes._(hub ?? RepoChanges.shared);
    final result = await transaction((txn) async {
      final w = _Write(this, txn, changes);
      try {
        return await runZoned(() => action(txn, changes), zoneValues: {_zoneKey: w});
      } finally {
        w.open = false;
      }
    });
    changes._flush();
    return result;
  }

  /// Tells what was written without [write] or [writeRow]: a change of several steps that are not one transaction, or news of a write
  /// made elsewhere. At once (inside a [write]: with the rest, after its commit).
  void tellWritten(void Function(Changes changes) say, {RepoChanges? hub}) {
    final outer = _outer;
    if (outer != null) return say(outer.changes);
    final changes = Changes._(hub ?? RepoChanges.shared);
    say(changes);
    changes._flush();
  }

  /// [write] without a transaction of its own, for a single statement (which SQLite commits by itself) and for writes that are not
  /// one transaction today: what they changed is told when [action] returns. Inside a [write] it is part of that one.
  Future<T> writeRow<T>(Future<T> Function(DatabaseExecutor db, Changes changes) action, {RepoChanges? hub}) async {
    final outer = _outer;
    if (outer != null) return action(outer.txn, outer.changes);
    final changes = Changes._(hub ?? RepoChanges.shared);
    final result = await action(this, changes);
    changes._flush();
    return result;
  }
}
