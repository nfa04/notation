import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/note_ai.dart';
import '../ai/text_provider.dart';
import '../data/cited_places_repository.dart';
import '../data/learning_repository.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../transcript/spoken.dart' show spokenMark;
import '../transcript/transcript.dart' show clockText;
import '../util/user_message.dart';
import '../widgets/delete_rule.dart';
import 'add_to_note.dart';
import 'assistant_panel.dart' show ChatText;

/// In the "Made" tab, with other sources than the open note chosen: make a summary or a study guide from them, and what was made before,
/// each with the notes it drew on. It is kept with the course when the sources are a course, else with the open note.
class SourcesMadeList extends StatefulWidget {
  final AssistantChat chat;
  final NoteAi noteAi;

  /// The open note; null: there is none, and only a course keeps what is made.
  final String? noteId;

  /// Puts text in the note; null: not offered.
  final AddToNote? onAdd;
  /// Plays a moment of a recording that something was made from; null: the moments are not offered.
  final void Function(String noteId, String audioId, int ms)? onPlayMoment;
  const SourcesMadeList({super.key, required this.chat, required this.noteAi, this.noteId, this.onAdd, this.onPlayMoment});

  @override
  State<SourcesMadeList> createState() => _SourcesMadeListState();
}

class _SourcesMadeListState extends State<SourcesMadeList> {
  List<SourcesMade> _made = const [];
  final _open = <String>{};
  final _subscriptions = <StreamSubscription<Object?>>[];
  AiCancel? _making;
  String? _course, _error;
  var _reading = 0;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_scopeChanged);
    final database = widget.noteAi.notes.database;
    _subscriptions
      ..add(LearningRepository(database).changes.listen((_) => _read()))
      ..add(CitedPlacesRepository(database).changes.listen((_) => _read()));
    _course = widget.chat.scope?.course?.id;
    _read();
  }

  @override
  void dispose() {
    widget.chat.removeListener(_scopeChanged);
    for (final s in _subscriptions) {
      s.cancel();
    }
    _making?.cancel();
    super.dispose();
  }

  void _scopeChanged() {
    final course = widget.chat.scope?.course?.id;
    if (course != _course) {
      _course = course;
      _read();
    }
    if (mounted) setState(() {});
  }

  Future<void> _read() async {
    final token = ++_reading;
    final made = await widget.noteAi.madeFromSources(course: _course, noteId: widget.noteId);
    if (mounted && token == _reading) setState(() => _made = made);
  }

  Future<void> _make(NoteAiKind kind) async {
    final cancel = AiCancel();
    setState(() {
      _making = cancel;
      _error = null;
    });
    try {
      // (the open note as it is now)
      await widget.chat.scoping!.save?.call();
      final sources = await widget.chat.scope!.notes(widget.noteAi.notes);
      await widget.noteAi.makeFromSources(kind, sources, course: _course, noteId: widget.noteId, cancel: cancel);
    } catch (e) {
      _error = userMessage(e);
    }
    if (!mounted) return;
    setState(() => _making = null);
    await _read();
  }

  Future<void> _delete(SourcesMade made) async {
    Future<void> Function()? back;
    await deleteWithUndo(context, message: tr('Deleted'), remove: () async {
      back = await widget.noteAi.removeMade(made);
      await _read();
    }, restore: () async {
      await back?.call();
      await _read();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scoping = widget.chat.scoping, scope = widget.chat.scope;
    final offered = scoping != null && scope != null && !scope.onlyHere && (_course != null || widget.noteId != null);
    if (!offered && _made.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (offered) ...[
        const Padding(padding: EdgeInsets.fromLTRB(8, 4, 8, 4), child: Text('Make from the chosen sources')),
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final kind in NoteAi.fromSourcesKinds)
            ActionChip(key: ValueKey('sources-make-${kind.id}'), label: Text(kind.label), onPressed: _making != null ? null : () => _make(kind)),
          if (_making != null) ...[
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            TextButton(onPressed: () => _making?.cancel(), child: const Text('Stop')),
          ],
        ]),
        if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text.verbatim(_error!, style: TextStyle(color: scheme.error))),
      ],
      for (final m in _made)
        Card(
          key: ValueKey('sources-made-${m.id}'),
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ListTile(
              dense: true,
              title: Text(m.label),
              subtitle: Text.verbatim('${formatDate(m.at)} · ${tr('Sources: {names}', {'names': m.sources.values.join(', ')})}', style: small),
              trailing: Icon(_open.contains(m.id) ? Symbols.expand_less : Symbols.expand_more, size: 20),
              onTap: () => setState(() => _open.contains(m.id) ? _open.remove(m.id) : _open.add(m.id)),
            ),
            if (_open.contains(m.id)) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: ChatText(m.content, color: scheme.onSurface)),
            if (widget.onPlayMoment != null && m.cites.any((c) => c.moment != null))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(spacing: 6, children: [
                  for (final c in m.cites)
                    if (c.moment case final at?)
                      ActionChip(
                        key: ValueKey('sources-moment-${m.id}-${at.ms}'),
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        label: Text.verbatim('$spokenMark${clockText(at.ms / 1000)}', semanticsLabel: '${tr('Play from here')}, ${clockText(at.ms / 1000)}'),
                        onPressed: () => widget.onPlayMoment!(c.noteId, at.audioId, at.ms),
                      ),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(children: [
                if (widget.onAdd != null) AddToNoteMenu(key: ValueKey('sources-add-${m.id}'), onSelected: (target) => widget.onAdd!(m.content, target), canKeep: false),
                IconButton(tooltip: tr('Copy'), icon: const Icon(Symbols.content_copy, size: 18), onPressed: () => Clipboard.setData(ClipboardData(text: m.content))),
                IconButton(key: ValueKey('sources-delete-${m.id}'), tooltip: tr('Delete'), icon: const Icon(Symbols.delete, size: 18), onPressed: () => _delete(m)),
              ]),
            ),
          ]),
        ),
    ]);
  }
}
