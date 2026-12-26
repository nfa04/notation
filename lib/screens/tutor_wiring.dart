import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../ai/assistant_chat.dart';
import '../ai/student_context.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import 'review_view.dart';
import 'tutor_knows.dart';
import 'tutor_starters.dart';

/// The notes [chat] may read, for what the tutor is told of the person: with no sources to choose, or only "this note", the open note
/// [noteId] alone; else the notes of the chosen sources. Null: all of them (a chat over the library that keeps no sources).
Future<Set<String>?> chatReads(AssistantChat chat, {String? noteId}) async {
  final scope = chat.scope, scoping = chat.scoping;
  if (scope != null && scoping != null && !scope.onlyHere) return scope.notes(scoping.notes);
  if (noteId != null) return {noteId};
  return scope == null ? null : <String>{};
}

/// Lets the tutor of [chat] be told what [source] knows, from the notes the chat may read.
void tellTutor(AssistantChat chat, StudentContextSource source, {String? noteId}) {
  chat.studentContext = () async {
    final known = await source.read(noteId: noteId, within: await chatReads(chat, noteId: noteId));
    return known.isEmpty ? null : (text: known.forModel(), noteIds: known.noteIds);
  };
}

/// What a tap on a starter does. Only a tap: nothing is asked by itself. A starter's question holds names from the notes, so it never
/// changes anything, however it reads.
void pickStarter(AssistantChat chat, TutorStarter starter, {required VoidCallback review}) {
  switch (starter.kind) {
    case TutorStarterKind.cards:
      review();
    case TutorStarterKind.checkWork:
      unawaited(chat.checkWork(starter.page ?? 0));
    case TutorStarterKind.fading || TutorStarterKind.exam || TutorStarterKind.askPage:
      unawaited(chat.ask(starter.question, answerOnly: true));
  }
}

bool _openingReview = false;

/// The app's review of the cards that are due: those of the open note when the starter counted those, else those of the notes the chat
/// may read ([within]; null: all). Locked notes are left out.
Future<void> reviewDueCards(BuildContext context, {required CardRepository cards, required NoteRepository notes, String? noteId, required StudentContext known, Set<String>? within}) async {
  // (a second tap while the notes are read does not open a second review)
  if (_openingReview) return;
  _openingReview = true;
  final Set<String> open;
  try {
    open = {for (final n in await notes.listNotes()) if (!n.locked && (within == null || within.contains(n.id))) n.id};
  } finally {
    _openingReview = false;
  }
  final sources = known.dueHere > 0 && open.contains(noteId) ? {noteId!} : open;
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards, sources: sources)));
}

/// Reads something of the notes [chat] may read, and again when [source] or the chat's sources change.
abstract class _ReadsState<T extends StatefulWidget, R> extends State<T> {
  StudentContextSource get source;
  AssistantChat get chat;
  Future<R> read();

  R? value;
  String _scope = '';
  int _run = 0;
  StudentContextSource? _listening;
  AssistantChat? _of;

  String get _scopeNow => jsonEncode(chat.scope?.toJson());

  void listen() {
    _listening = source..addListener(reread);
    _of = chat..addListener(_chatChanged);
    _scope = _scopeNow;
  }

  void unlisten() {
    _listening?.removeListener(reread);
    _of?.removeListener(_chatChanged);
  }

  void _chatChanged() {
    final now = _scopeNow;
    if (now == _scope) return;
    _scope = now;
    reread();
  }

  Future<void> reread() async {
    final run = ++_run;
    // (what was shown goes at once: it may name a note that was just locked or left the sources)
    if (mounted && value != null) setState(() => value = null);
    try {
      final found = await read();
      if (mounted && run == _run) setState(() => value = found);
    } catch (e) {
      debugPrint('what the tutor knows could not be read: $e');
    }
  }

  @override
  void initState() {
    super.initState();
    listen();
    reread();
  }

  @override
  void dispose() {
    unlisten();
    super.dispose();
  }
}

/// The starters of an empty conversation with the tutor, from what [source] knows now.
class TutorStartersHere extends StatefulWidget {
  final StudentContextSource source;
  final AssistantChat chat;
  final String? noteId;

  /// The page shown, zero-based.
  final int? page;
  final bool canCheckWork, canReview;
  final void Function(TutorStarter starter, StudentContext known, Set<String>? within) onPick;

  const TutorStartersHere({super.key, required this.source, required this.chat, this.noteId, this.page, this.canCheckWork = false, this.canReview = false, required this.onPick});

  @override
  State<TutorStartersHere> createState() => _TutorStartersHereState();
}

class _TutorStartersHereState extends _ReadsState<TutorStartersHere, (StudentContext, Set<String>?)> {
  @override
  StudentContextSource get source => widget.source;
  @override
  AssistantChat get chat => widget.chat;

  @override
  Future<(StudentContext, Set<String>?)> read() async {
    final within = await chatReads(widget.chat, noteId: widget.noteId);
    return (await widget.source.read(noteId: widget.noteId, within: within), within);
  }

  @override
  void didUpdateWidget(TutorStartersHere old) {
    super.didUpdateWidget(old);
    final other = old.source != widget.source || old.chat != widget.chat;
    if (other) {
      unlisten();
      listen();
    }
    if (other || old.noteId != widget.noteId || old.page != widget.page) reread();
  }

  @override
  Widget build(BuildContext context) {
    final (known, within) = value ?? (StudentContext.empty, null);
    return TutorStarters(
      context: known,
      noteId: widget.noteId,
      page: widget.page,
      canCheckWork: widget.canCheckWork,
      canReview: widget.canReview,
      onPick: (starter) => widget.onPick(starter, known, within),
    );
  }
}

/// "What the tutor knows" for the notes [chat] may read.
class TutorKnowsHere extends StatefulWidget {
  final StudentContextSource source;
  final AssistantChat chat;
  final String? noteId;
  final VoidCallback onBack;
  final VoidCallback? onOpenHub;

  const TutorKnowsHere({super.key, required this.source, required this.chat, this.noteId, required this.onBack, this.onOpenHub});

  @override
  State<TutorKnowsHere> createState() => _TutorKnowsHereState();
}

class _TutorKnowsHereState extends _ReadsState<TutorKnowsHere, ({Set<String>? within})> {
  @override
  StudentContextSource get source => widget.source;
  @override
  AssistantChat get chat => widget.chat;

  @override
  Future<({Set<String>? within})> read() async => (within: await chatReads(widget.chat, noteId: widget.noteId));

  @override
  Widget build(BuildContext context) {
    final read = value;
    // (nothing is read before it is known what may be)
    if (read == null) return const Center(child: CircularProgressIndicator.adaptive());
    return TutorKnowsView(source: widget.source, noteId: widget.noteId, within: read.within, onBack: widget.onBack, onOpenHub: widget.onOpenHub);
  }
}
