import 'dart:async';

import 'package:flutter/widgets.dart' show BuildContext;

import 'models/editor_handles.dart';
import 'reminders/reminder.dart' show ReminderKind;

/// What a note was asked to be gone through with (see [NavigationRequests.requestCoach]).
typedef CoachRequest = ({(int, int)? range, String? focusTopic, bool? autoSkip, void Function(BuildContext context, bool finished)? back});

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

  final Map<String, String> _fragments = {};
  late final StreamController<String> _fragmentController = StreamController<String>.broadcast();

  /// The ids of the notes that were asked to be shown at a place (see [showFragment]); editors listen and look at [fragmentFor].
  Stream<String> get fragmentRequests => _fragmentController.stream;

  /// The place (`^id` or a heading) that note [noteId] was asked to be shown at and has not been yet, or null.
  String? fragmentFor(String noteId) => _fragments[noteId];

  /// Whether any note waits to be shown at a place.
  bool get hasFragments => _fragments.isNotEmpty;

  /// The editor of [noteId] went there (or the place is not in the note).
  void fragmentDone(String noteId) => _fragments.remove(noteId);

  /// Asks the editor of note [noteId] to scroll to [fragment]: an editor that is open does so at once, one that is still loading when
  /// it has the text. Call it once the note is on screen.
  void showFragment(String noteId, String fragment) {
    _fragments[noteId] = fragment;
    if (!_fragmentController.isClosed) _fragmentController.add(noteId);
  }

  // ---- showing what an answer cites

  final Map<String, ({int? page, String quote, bool correct})> _citations = {};
  late final StreamController<String> _citationController = StreamController<String>.broadcast();

  /// The ids of the notes that were asked to show a cited passage (see [showCitation]).
  Stream<String> get citationRequests => _citationController.stream;

  /// The passage note [noteId] was asked to show and has not yet, or null.
  ({int? page, String quote, bool correct})? citationFor(String noteId) => _citations[noteId];

  /// The editor of [noteId] showed it.
  void citationDone(String noteId) => _citations.remove(noteId);

  /// Asks the editor of note [noteId] to light up [quote] (a few words of it, on [page]) and, with [correct], to ask what the handwriting
  /// there really says. Call it once the note is on screen.
  void showCitation(String noteId, int? page, String quote, {bool correct = false}) {
    _citations[noteId] = (page: page, quote: quote, correct: correct);
    if (!_citationController.isClosed) _citationController.add(noteId);
  }

  // ---- walking through a note with the coach

  final Map<String, CoachRequest> _coaching = {};
  late final StreamController<String> _coachController = StreamController<String>.broadcast();

  /// The ids of the notes that were asked to be gone through with the coach (see [requestCoach]).
  Stream<String> get coachRequests => _coachController.stream;

  /// What note [noteId] was asked to be gone through and has not yet, or null.
  CoachRequest? coachFor(String noteId) => _coaching[noteId];

  /// The editor of [noteId] opened the coach.
  void coachDone(String noteId) => _coaching.remove(noteId);

  /// Asks the editor of [noteId] to open the coach, on the pages [range] only when given; [back] leads back to what asked for it, told
  /// whether the walk got to its end. [autoSkip] says whether non-important slides are skipped (null: as the person left it). Call it
  /// before the note is put on screen.
  void requestCoach(String noteId, {(int, int)? range, String? focusTopic, bool? autoSkip, void Function(BuildContext context, bool finished)? back}) {
    _coaching[noteId] = (range: range, focusTopic: focusTopic, autoSkip: autoSkip, back: back);
    if (!_coachController.isClosed) _coachController.add(noteId);
  }


  final Map<String, ({String audioId, int ms})> _moments = {};
  late final StreamController<String> _momentController = StreamController<String>.broadcast();

  /// The ids of the notes that were asked to play a moment (see [showMoment]).
  Stream<String> get momentRequests => _momentController.stream;

  /// The moment note [noteId] was asked to play and has not yet, or null.
  ({String audioId, int ms})? momentFor(String noteId) => _moments[noteId];

  /// The editor of [noteId] played it.
  void momentDone(String noteId) => _moments.remove(noteId);

  /// Asks the editor of note [noteId] to play the recording [audioId] from [ms] (a citation of something that was said). Call it once the
  /// note is on screen.
  void showMoment(String noteId, String audioId, int ms) {
    _moments[noteId] = (audioId: audioId, ms: ms);
    if (!_momentController.isClosed) _momentController.add(noteId);
  }

  // ---- offering to record a lecture

  final Set<String> _recordingOffers = {};
  late final StreamController<String> _offerController = StreamController<String>.broadcast();

  /// The ids of the notes whose editor was asked to offer a recording (see [offerRecording]).
  Stream<String> get recordingOffers => _offerController.stream;

  /// Whether the editor of [noteId] was asked to offer a recording and has not yet.
  bool recordingOffered(String noteId) => _recordingOffers.contains(noteId);

  /// The editor made the offer (or cannot).
  void recordingOfferDone(String noteId) => _recordingOffers.remove(noteId);

  /// Asks the editor of [noteId] to offer to record the lecture: a message with a button, once the note is open. Nothing is recorded until
  /// the person presses that button.
  void offerRecording(String noteId) {
    _recordingOffers.add(noteId);
    if (!_offerController.isClosed) _offerController.add(noteId);
  }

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
    _fragmentController.close();
    _citationController.close();
    _coachController.close();
    _momentController.close();
    _offerController.close();
  }
}
