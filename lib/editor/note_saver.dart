import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:notation_content/data/note_data.dart';
import '../models/note_save_state.dart';
import 'editor_document_session.dart';
import 'editor_save_controller.dart';

/// Writes the open note: one save at a time and in order, nothing when there is nothing new, a try again after a failed one. What the
/// person is told of it is up to the editor, through the callbacks.
class NoteSaver {
  NoteSaver({
    required this.session,
    required bool Function() alive,
    required bool Function() loaded,
    required int Function() signature,
    required NoteData Function() snapshot,
    required String Function(String remoteTitle) conflictCopyTitle,
    required VoidCallback copyMade,
    required VoidCallback deletedElsewhere,
    required void Function(Object error) failed,
    required VoidCallback savedAgain,
    required VoidCallback retry,
    required Future<void>? Function() committed,
  })  : _alive = alive,
        _loaded = loaded,
        _signature = signature,
        _snapshot = snapshot,
        _conflictCopyTitle = conflictCopyTitle,
        _copyMade = copyMade,
        _deletedElsewhere = deletedElsewhere,
        _failed = failed,
        _savedAgain = savedAgain,
        _retry = retry,
        _committed = committed;

  final EditorDocumentSession session;
  final EditorSaveController ctrl = EditorSaveController();

  /// Whether the editor is still shown, and the note loaded.
  final bool Function() _alive, _loaded;
  final int Function() _signature;
  final NoteData Function() _snapshot;
  final String Function(String remoteTitle) _conflictCopyTitle;

  /// Another version was kept as a copy; the note was deleted elsewhere (told once); a save failed (told once until one goes through);
  /// one went through after failures.
  final VoidCallback _copyMade, _deletedElsewhere, _savedAgain;
  final void Function(Object error) _failed;

  /// The whole save again, after a failed one.
  final VoidCallback _retry;

  /// What is done in the same step after the note was written; null when there is nothing, and the next save then goes on at once.
  final Future<void>? Function() _committed;

  /// Whether what is on screen is written (the word beside the title); [changes] counts the changes, so that a save that finishes after
  /// a newer change does not say "Saved".
  final ValueNotifier<NoteSaveState> state = ValueNotifier(NoteSaveState.saved);
  int changes = 0;

  /// The newest change known to be in what is written (or being written), and the saves under way.
  int _confirmed = 0, _writing = 0;
  int? _queued;

  /// Whether a save is under way.
  bool get writing => _writing > 0;
  int get writes => _writing;

  /// Whether what is here, with fingerprint [signature], is in the database and nothing is being written.
  bool settledAt(int signature) => _writing == 0 && signature == ctrl.lastSavedSignature;

  void _settle() {
    if (_alive() && _writing == 0 && ctrl.failures == 0 && _confirmed == changes) state.value = NoteSaveState.saved;
  }

  /// Writes the note as it is now, after what is still being written; [signature] is its fingerprint.
  Future<void> save([int? signature]) {
    final sig = signature ?? _signature();
    final at = changes;
    final loaded = _loaded();
    final skip = !loaded || settledAt(sig) || (_writing > 0 && sig == _queued);
    if (skip) {
      // (nothing new to write: once what is being written is through, it is all saved; no step is added to the chain)
      if (loaded && _writing == 0) {
        _confirmed = at;
        _settle();
      }
      return ctrl.chain;
    }
    _writing++;
    _queued = sig;
    if (_alive()) state.value = NoteSaveState.saving;
    final note = _snapshot();
    // one save at a time, in order
    return ctrl.enqueue(() async {
      var committed = false;
      try {
        final result = await session.saveWithConflictResolution(note: note, conflictCopyTitle: _conflictCopyTitle);
        switch (result.status) {
          case EditorSaveStatus.committed:
            committed = true;
            if (at > _confirmed) _confirmed = at;
            _wentThrough();
            ctrl.recordSuccess(sig);
            if (result.madeCopy && _alive()) _copyMade();
          case EditorSaveStatus.deleted:
            ctrl.recordFailure();
            if (_alive()) state.value = NoteSaveState.failed;
            _noteGone();
          case EditorSaveStatus.secondConflict:
            ctrl.recordFailure();
            if (_alive()) state.value = NoteSaveState.failed;
            _saveFailed(StateError('conflict'));
        }
      } catch (e) {
        ctrl.recordFailure(); // try again on the next change
        debugPrint('saving note failed: $e');
        if (_alive()) state.value = NoteSaveState.failed;
        _saveFailed(e);
      } finally {
        _writing--;
        if (_writing == 0) _queued = null;
        _settle();
      }
      if (committed) {
        if (_committed() case final more?) await more;
      }
    });
  }

  /// The note was deleted elsewhere: it is not brought back, and not tried again.
  void _noteGone() {
    ctrl.cancelTimers();
    final first = ctrl.failures == 0;
    ctrl.failures++;
    if (first && _alive()) _deletedElsewhere();
  }

  /// A save did not go through (no room left on the device, the database is locked): it is tried again after 3 seconds, then 10, then
  /// every 30, for as long as the note is open, and not only when something changes.
  void _saveFailed(Object e) {
    if (!_alive()) {
      ctrl.failures++;
      return;
    }
    ctrl.scheduleRetry(_retry);
    if (ctrl.failures == 1) _failed(e);
  }

  void _wentThrough() {
    if (ctrl.failures == 0) return;
    ctrl.failures = 0;
    if (_alive()) _savedAgain();
  }
}
