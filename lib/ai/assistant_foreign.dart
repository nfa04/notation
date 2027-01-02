part of 'assistant_chat.dart';

/// Keeping track of foreign text in a conversation (see `foreign_text.dart`).
extension AssistantForeign on AssistantChat {
  TextSources? get _textSources => textSources ?? (scoping == null ? null : TextSources.over(scoping!.notes));

  /// Takes down where the text is from that the model has been given up to [answer]: the open note, the notes named, read or drawn
  /// on (also by earlier answers), and what some tools give back.
  Future<void> _lookForeign(ChatMessage answer) async {
    final found = <TextSource>{};
    final ids = <String>{?(scoping?.here ?? openNote), ..._gave, ..._mentionedIds};
    for (final m in messages) {
      ids.addAll([...?m.drew, for (final r in m.refs) r.id, for (final s in m.sources) s.noteId, for (final k in m.known) k.noteId]);
    }
    for (final step in answer.steps) {
      final name = step.tool?.name ?? '';
      // (events come from invitations and subscribed calendars; an extension may answer with anything)
      if (name == 'calendar.events') found.add(TextSource.shared);
      if (name.startsWith('ext_')) found.add(TextSource.unknown);
      if (step.args['id'] case final String id) ids.add(id);
    }
    if (_textSources case final sources?) {
      for (final id in ids.where((id) => id.isNotEmpty)) {
        found.addAll(await sources.of(id));
      }
    }
    // (a conversation that was cleared meanwhile has read nothing)
    if (messages.contains(answer)) _foreign.addAll(found);
  }

  /// Whether a change of [tool] is one the foreign text of this conversation is asked about for each time, also on a card.
  bool _foreignHolds(AgentTool tool) => _foreign.isNotEmpty && !tool.onlyReads && !changesKeptInNote.contains(tool.name);

  /// Text of this conversation was saved into note [noteId]: the note is marked with where it may be from.
  Future<void> markSaved(String noteId) async {
    for (final source in {..._foreign, if (_webRead) TextSource.web}) {
      await _textSources?.mark(noteId, source);
    }
  }

  /// After a change that worked: the note it wrote in, or made, carries the sources on.
  Future<void> _markWritten(AgentTool tool, AgentStep step) async {
    final target = step.madeNote ?? (writesInOtherNote.contains(tool.name) ? '${step.args['id'] ?? ''}'.trim() : tool.changesNote ? scoping?.here ?? openNote : null);
    if (target != null && target.isNotEmpty) await markSaved(target);
  }
}
