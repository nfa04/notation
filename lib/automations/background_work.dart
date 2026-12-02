import 'dart:async';

import 'automation.dart';
import 'automation_hub.dart';

/// The work that goes on after a rule said "...in the background": one queue for each kind (a model answers one thing at a time, a
/// note is read and packed one at a time), and what settles when it is done.
class BackgroundWork {
  final AutomationHub _hub;
  BackgroundWork(this._hub);

  /// Handwriting being read.
  Future<void> ink = Future.value();

  /// The assistant (language model) at work.
  Future<void> assistant = Future.value();

  /// Files and backups being written.
  Future<void> files = Future.value();

  /// Notes being filed.
  Future<void> sorting = Future.value();

  /// PDFs being written.
  Future<void> pdfs = Future.value();

  /// Runs [work] after the earlier work of the assistant (a model answers one thing at a time) and notes what it came to as the result
  /// of [a]; the note counts as dealt with for [event] even when the work failed, so it is not tried at every closing.
  void withAssistant(Automation a, String noteId, AutomationEvent? event, Future<String> Function() work, {String? title}) {
    _hub.log.deferred();
    assistant = assistant.then((_) async {
      final (result, steps, _) = await _hub.log.recorded(work);
      _hub.log.record(a, result, noteId: noteId.isEmpty ? null : noteId, title: title ?? '', steps: steps);
      if (event != null && onlyWhenChanged(event)) await _hub.remember(a.id, noteId, event);
      await _hub.markRan(a.id, title == null ? result : '"$title": $result');
    }).catchError((Object _) {});
  }

  /// Does [work] in the background, or on the spot (and says what it came to) when a chain is running and the next step needs it.
  Future<String> background(Automation a, String noteId, AutomationEvent? event, Future<String> Function() work, String started, {String? title}) async {
    if (_hub.log.inline) return work();
    withAssistant(a, noteId, event, work, title: title);
    return started;
  }
}
