import 'dart:async';

import 'package:flutter/widgets.dart' show BuildContext;

import 'models/editor_handles.dart';
import 'reminders/reminder.dart' show ReminderKind;

/// Something a service wants the window to show: a note, the calendar, a study session. Services publish these to
/// [NavigationRequests]; the shell (the frame of the app) is the only one that knows how to show them.
sealed class NavigationRequest {
  const NavigationRequest();
}

/// Open a note (in a tab).
class OpenNoteRequest extends NavigationRequest {
  final String noteId;

  const OpenNoteRequest(this.noteId);
}

/// The person tapped the notification of a reminder; the shell decides what that opens (a note, the calendar, a study session, the review).
class ReminderTappedRequest extends NavigationRequest {
  final ReminderKind kind;
  final String? refId;

  const ReminderTappedRequest(this.kind, this.refId);
}

/// Where services publish what they want shown, and what the shell can be asked while it is on screen.
///
/// * Requests: [publish] hands a request to the shell's listener ([requests]). While there is no listener (the app is starting,
///   or the window is closed and the app runs in the background) requests wait in a queue and are delivered, in order, to the
///   next one that listens. The queue is bounded: the oldest request goes first when it is full.
/// * Questions: the shell [attachShell]es answers to what services ask of it (the editor that has a note open, which notes
///   are open, a place in the window to draw or ask on) and [detachShell]es them when it goes. Without a shell, the answers are
///   "none": no editor, no note held, no window.
class NavigationRequests {
  static const maxQueued = 32;

  final _queue = <NavigationRequest>[];
  late final StreamController<NavigationRequest> _controller = StreamController<NavigationRequest>.broadcast(onListen: _deliverQueued);

  /// What is waiting for a shell to listen.
  List<NavigationRequest> get queued => List.unmodifiable(_queue);

  /// The requests, as they are published. The ones that came before anyone listened arrive first.
  Stream<NavigationRequest> get requests => _controller.stream;

  void publish(NavigationRequest request) {
    if (_controller.hasListener) {
      _controller.add(request);
    } else {
      if (_queue.length >= maxQueued) _queue.removeAt(0);
      _queue.add(request);
    }
  }

  void _deliverQueued() {
    // (in a microtask: the listener that caused this is added by now)
    scheduleMicrotask(() {
      while (_queue.isNotEmpty && _controller.hasListener) {
        _controller.add(_queue.removeAt(0));
      }
    });
  }

  NoteEditorHandle? Function(String id)? _editorOf;
  Set<String> Function()? _heldNotes;
  BuildContext? Function()? _context;
  Object? _shell;

  /// Whether a shell is on screen now.
  bool get hasShell => _shell != null;

  /// The shell tells what it can answer while it is mounted. [owner] is the shell itself (to know whose answers to take back).
  void attachShell({required Object owner, required NoteEditorHandle? Function(String id) editorOf, required Set<String> Function() heldNotes, required BuildContext? Function() context}) {
    _shell = owner;
    _editorOf = editorOf;
    _heldNotes = heldNotes;
    _context = context;
  }

  /// The shell is gone (a newer shell that already attached is not affected).
  void detachShell(Object owner) {
    if (!identical(_shell, owner)) return;
    _shell = null;
    _editorOf = null;
    _heldNotes = null;
    _context = null;
  }

  /// The editor that has note [id] open now, if there is one.
  NoteEditorHandle? editorOf(String id) => _editorOf?.call(id);

  /// The notes an editor holds now (a sync does not replace these).
  Set<String> heldNotes() => _heldNotes?.call() ?? const {};

  /// Something in the window that can show a dialog or host a drawing; null: there is no window.
  BuildContext? context() => _context?.call();

  void dispose() {
    _controller.close();
  }
}
