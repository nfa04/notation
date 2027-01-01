import 'dart:async';

import 'package:flutter/widgets.dart' show BuildContext, InheritedWidget;

import '../models/editor_handles.dart';
import '../reminders/reminder.dart' show ReminderKind;

/// Something a service wants the window to show: a note, the calendar, a study session. Services publish these to
/// [NavigationRequests]; the shell (the frame of the app) is the only one that knows how to show them.
sealed class NavigationRequest {
  const NavigationRequest();
}

/// Open a note (in a tab), at [fragment] when there is one: `^id` for a block of its written document, else the words of a heading.
class OpenNoteRequest extends NavigationRequest {
  final String noteId;
  final String? fragment;

  const OpenNoteRequest(this.noteId, {this.fragment});
}

/// The person tapped the notification of a reminder; the shell decides what that opens (a note, the calendar, a study session, the review).
class ReminderTappedRequest extends NavigationRequest {
  final ReminderKind kind;
  final String? refId;

  const ReminderTappedRequest(this.kind, this.refId);
}

/// What a home-screen widget, the quick-settings tile or an app shortcut asked for: a new note, the search, or a to-do (see `parseLaunchAction`).
enum LaunchActionKind { newNote, search, task }

class LaunchActionRequest extends NavigationRequest {
  final LaunchActionKind kind;

  /// The to-do, for [LaunchActionKind.task].
  final String? id;

  const LaunchActionRequest(this.kind, {this.id});
}

/// What a `notation://widget/<new|search|task?id=...>` link asks for, or null when it is not one. (The quick capture of the widgets is
/// the existing `notation://capture` link.)
LaunchActionRequest? parseLaunchAction(Uri uri) {
  if (uri.scheme != 'notation' || uri.host != 'widget') return null;
  final what = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
  switch (what) {
    case 'new':
      return const LaunchActionRequest(LaunchActionKind.newNote);
    case 'search':
      return const LaunchActionRequest(LaunchActionKind.search);
    case 'task':
      final id = uri.queryParameters['id'];
      return LaunchActionRequest(LaunchActionKind.task, id: id == null || id.isEmpty ? null : id);
    default:
      return null;
  }
}

/// A note, and a place in it (or something to do there) that its editor takes once it has the note: see [NavigationRequests.go]. The
/// shell puts the note on screen; a new kind of jump is a new subclass.
sealed class Destination {
  final String noteId;

  const Destination(this.noteId);
}

/// A block or heading: [fragment] is `^id` for a block of the written document, else the words of a heading (or a quote's place).
class AtFragment extends Destination {
  final String fragment;

  const AtFragment(super.noteId, this.fragment);
}

/// What an answer cites: the editor lights up [quote] (a few words of it, on [page]) and, with [correct], asks what the handwriting there
/// really says.
class AtCitation extends Destination {
  final int? page;
  final String quote;
  final bool correct;

  const AtCitation(super.noteId, this.page, this.quote, {this.correct = false});
}

/// Going through the note with the coach, on the pages [range] only when given; [back] leads back to what asked for it, told whether the
/// walk got to its end. [autoSkip] says whether non-important slides are skipped (null: as the person left it).
class AtCoach extends Destination {
  final (int, int)? range;
  final String? focusTopic;
  final bool? autoSkip;
  final void Function(BuildContext context, bool finished)? back;

  const AtCoach(super.noteId, {this.range, this.focusTopic, this.autoSkip, this.back});
}

/// A moment of a recording of the note, to play from [ms] (a citation of something that was said).
class AtMoment extends Destination {
  final String audioId;
  final int ms;

  const AtMoment(super.noteId, this.audioId, this.ms);
}

/// The offer to record the lecture: a message with a button, once the note is open. Nothing is recorded until the person presses it.
class AtRecordingOffer extends Destination {
  const AtRecordingOffer(super.noteId);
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

  // ---- going to a place in a note

  /// What waits for an editor: of each kind the latest one asked of each note.
  final Map<(String, Type), Destination> _pending = {};
  late final StreamController<Destination> _destinations = StreamController<Destination>.broadcast();

  /// The destinations as they are asked for; editors listen, and look at what is [pending] for their note.
  Stream<Destination> get destinations => _destinations.stream;

  /// Asks the editor of the note to go to [destination]: one that is open does so at once, one that is still loading when it has the
  /// note. Call it once the note is on screen (or about to be).
  void go(Destination destination) {
    _pending[(destination.noteId, destination.runtimeType)] = destination;
    if (!_destinations.isClosed) _destinations.add(destination);
  }

  /// The destination of kind [T] that note [noteId] was asked to go to and has not yet, or null.
  T? pending<T extends Destination>(String noteId) => _pending[(noteId, T)] as T?;

  /// Whether any note has a destination of kind [T] waiting.
  bool waiting<T extends Destination>() => _pending.values.any((d) => d is T);

  /// The editor went to [destination] (or cannot: it is not in the note).
  void done(Destination destination) => _pending.remove((destination.noteId, destination.runtimeType));

  ({String id, String title})? Function()? _activeNote;

  /// The note the person is writing in (the one that has the keyboard), or null.
  ({String id, String title})? activeNote() => _activeNote?.call();

  NoteEditorHandle? Function(String id)? _editorOf;
  Set<String> Function()? _heldNotes;
  Set<String> Function()? _activeFilePaths;
  BuildContext? Function()? _context;
  Object? _shell;

  /// Whether a shell is on screen now.
  bool get hasShell => _shell != null;

  /// The shell tells what it can answer while it is mounted. [owner] is the shell itself (to know whose answers to take back).
  void attachShell({
    required Object owner,
    required NoteEditorHandle? Function(String id) editorOf,
    required Set<String> Function() heldNotes,
    required BuildContext? Function() context,
    ({String id, String title})? Function()? activeNote,
    Set<String> Function()? activeFilePaths,
  }) {
    _shell = owner;
    _activeNote = activeNote;
    _editorOf = editorOf;
    _heldNotes = heldNotes;
    _context = context;
    _activeFilePaths = activeFilePaths;
  }

  /// The shell is gone (a newer shell that already attached is not affected).
  void detachShell(Object owner) {
    if (!identical(_shell, owner)) return;
    _shell = null;
    _editorOf = null;
    _heldNotes = null;
    _context = null;
    _activeNote = null;
    _activeFilePaths = null;
  }

  /// The editor that has note [id] open now, if there is one.
  NoteEditorHandle? editorOf(String id) => _editorOf?.call(id);

  /// The notes an editor holds now (a sync does not replace these).
  Set<String> heldNotes() => _heldNotes?.call() ?? const {};

  /// File paths currently referenced by open editors (including their undo/redo histories), protected from garbage collection.
  Set<String> activeFilePaths() => _activeFilePaths?.call() ?? const {};

  /// Something in the window that can show a dialog or host a drawing; null: there is no window.
  BuildContext? context() => _context?.call();

  void dispose() {
    _controller.close();
    _destinations.close();
  }
}

/// The [NavigationRequests] of the app, for the widgets below it that are asked to go somewhere.
class NavigationScope extends InheritedWidget {
  final NavigationRequests navigation;

  const NavigationScope({super.key, required this.navigation, required super.child});

  /// Without a dependency: they never change for a running app.
  static NavigationRequests? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<NavigationScope>()?.navigation;

  @override
  bool updateShouldNotify(NavigationScope old) => !identical(old.navigation, navigation);
}
