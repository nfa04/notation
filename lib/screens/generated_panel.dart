import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../ai/note_ai.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_ai_repository.dart';
import '../l10n/language.dart';
import '../l10n/dates.dart';
import '../l10n/text.dart';
import 'add_to_note.dart';
import 'markdown_editor_page.dart';
import 'note_ai_sheet.dart' show writeHelp;

/// What the AI made of this note and kept with it (a summary, a study guide, slides, a quiz, action items), beside the page: read it
/// here, put it in the note (a text box, the written document, a page of its own), copy it, or open it where it can be used (slides,
/// quiz). What is not made yet is offered to be made.
class GeneratedPanel extends StatefulWidget {
  final NoteAiRepository store;
  final NoteAi? noteAi;
  final String noteId;

  /// Counts up when something was made, changed or removed, so that the list is read again.
  final ValueListenable<int> changed;

  /// Puts text in the note; [onAddOwn] a text the person wrote from nothing, which is not the assistant's (null: [onAdd]).
  final AddToNote onAdd;
  final AddToNote? onAddOwn;

  /// Opens [kind] where it is shown (and made, if it is not made yet).
  final void Function(NoteAiKind kind) onOpen;
  final VoidCallback? onClose;

  /// Told when the person wrote or changed something here (it is an edit of the note).
  final VoidCallback? onEdited;

  /// Opens the flashcards of the note (they are made and learnt in the assistant); null: not offered.
  final VoidCallback? onFlashcards;

  /// Whether the panel has its own heading; not when it is the "Made" tab of the assistant.
  final bool header;

  /// Shown first in the list: what was made from several sources.
  final Widget? top;

  const GeneratedPanel({super.key, required this.store, this.noteAi, required this.noteId, required this.changed, required this.onAdd, this.onAddOwn, required this.onOpen, this.onClose, this.onEdited, this.onFlashcards, this.header = true, this.top});

  /// The kinds whose result is text, which can be read in the panel and put in the note.
  static bool isText(NoteAiKind kind) => kind == NoteAiKind.summary || kind == NoteAiKind.studyGuide;

  @override
  State<GeneratedPanel> createState() => _GeneratedPanelState();
}

class _GeneratedPanelState extends State<GeneratedPanel> {
  List<({NoteAiRow row, bool stale})>? _rows;
  final _open = <NoteAiKind>{};
  final _openKept = <String>{};
  var _reading = 0;

  @override
  void initState() {
    super.initState();
    widget.changed.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    widget.changed.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final token = ++_reading;
    final rows = await widget.store.of(widget.noteId);
    final list = <({NoteAiRow row, bool stale})>[];
    // (the records of where text of the note came from are no items: looking at whether each is out of date would read its sources)
    for (final r in rows.where((r) => r.kind != NoteAiRow.originKind)) {
      var stale = false;
      try {
        stale = await widget.noteAi?.isStale(r) ?? false;
      } catch (_) {
        // (whether it is out of date is only a hint)
      }
      list.add((row: r, stale: stale));
    }
    if (mounted && token == _reading) setState(() => _rows = list);
  }

  /// Writes by hand: over [row], or a new [kind] where there is none.
  Future<void> _write(NoteAiKind? kind, {NoteAiRow? row}) async {
    final ai = widget.noteAi;
    if (ai == null) return;
    final text = await editMarkdown(context,
        title: tr(kind?.label ?? 'Edit'), initial: row?.content ?? '', help: kind == null ? null : writeHelp(kind));
    if (text == null || text == row?.content) return;
    if (kind != null) {
      await ai.write(widget.noteId, kind, text, from: row);
    } else {
      await ai.edit(row!, text);
    }
    widget.onEdited?.call();
    await _read();
  }

  static IconData _icon(NoteAiKind kind) => switch (kind) {
        NoteAiKind.summary => Symbols.short_text,
        NoteAiKind.presentation => Symbols.slideshow,
        NoteAiKind.studyGuide => Symbols.menu_book,
        NoteAiKind.quiz => Symbols.quiz,
        NoteAiKind.actions => Symbols.checklist,
      };

  String _when(DateTime t) => formatDate(t);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _rows;
    final made = {for (final r in rows ?? const <({NoteAiRow row, bool stale})>[]) NoteAiKind.byId(r.row.kind)};
    final anything = rows?.any((r) => r.row.kind == keptKind || NoteAiKind.byId(r.row.kind) != null) ?? false;
    return Material(
      key: const ValueKey('generated-panel'),
      color: scheme.surface,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.header) ...[
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8),
            child: Row(children: [
              const Icon(Symbols.auto_fix_high, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text('Made by the AI', style: Theme.of(context).textTheme.titleSmall)),
              if (widget.onClose != null) IconButton(key: const ValueKey('generated-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close, size: 20), onPressed: widget.onClose),
            ]),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: rows == null
              ? const Center(child: CircularProgressIndicator.adaptive())
              : ListView(padding: const EdgeInsets.all(8), children: [
                  ?widget.top,
                  for (final r in rows) _item(context, r.row, r.stale),
                  if (!anything)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text('Nothing here yet. A summary, a study guide, slides, a quiz or action items can be made from the note, and an answer of the assistant can be kept with "Add to the note"; they stay with the note, apart from its pages, and show here.',
                          key: const ValueKey('generated-none'), style: TextStyle(color: scheme.onSurfaceVariant)),
                    ),
                  const Padding(padding: EdgeInsets.fromLTRB(8, 16, 8, 4), child: Text('Make')),
                  Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    if (widget.noteAi != null && NoteAiKind.values.any((k) => k != NoteAiKind.quiz && !made.contains(k)))
                      PopupMenuButton<NoteAiKind>(
                        key: const ValueKey('generated-write'),
                        tooltip: tr('Write my own'),
                        onSelected: _write,
                        itemBuilder: (_) => [
                          for (final kind in NoteAiKind.values)
                            if (kind != NoteAiKind.quiz && !made.contains(kind)) PopupMenuItem(key: ValueKey('generated-write-${kind.id}'), value: kind, child: Text(kind.label)),
                        ],
                        child: const Chip(avatar: Icon(Symbols.edit_note, size: 16), label: Text('Write my own')),
                      ),
                    for (final kind in NoteAiKind.values)
                      if (!made.contains(kind))
                        ActionChip(
                          key: ValueKey('generated-make-${kind.id}'),
                          avatar: Icon(_icon(kind), size: 16),
                          label: Text(kind.label),
                          tooltip: tr(kind.description),
                          onPressed: () => widget.onOpen(kind),
                        ),
                    if (widget.onFlashcards != null)
                      ActionChip(
                        key: const ValueKey('generated-make-flashcards'),
                        avatar: const Icon(Symbols.style, size: 16),
                        label: const Text('Flashcards'),
                        tooltip: tr('Cards to learn the note by, one question each.'),
                        onPressed: widget.onFlashcards,
                      ),
                  ]),
                ]),
        ),
      ]),
    );
  }

  /// The first line of a kept text, without the marks of Markdown, as its name.
  static String _nameOf(String text) {
    final line = text.split('\n').map((l) => l.replaceAll(RegExp(r'^[#>\-*\s]+'), '').replaceAll(RegExp(r'[*_`]'), '').trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return line.length > 60 ? '${line.substring(0, 60)}...' : line;
  }

  /// A text that was kept with the note by the person (an answer of the assistant, for one): read it, put it in the note, or throw it away.
  Widget _kept(BuildContext context, NoteAiRow row) {
    final id = row.key;
    final open = _openKept.contains(id);
    return Card(
      key: ValueKey('generated-kept-$id'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          dense: true,
          leading: const Icon(Symbols.bookmark, size: 20),
          title: Text.verbatim(_nameOf(row.content), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(_when(row.createdAt)),
          trailing: Icon(open ? Symbols.expand_less : Symbols.expand_more),
          onTap: () => setState(() => open ? _openKept.remove(id) : _openKept.add(id)),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: WrittenText(row.content, key: ValueKey('generated-kept-text-$id')),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
            if (widget.noteAi != null)
              IconButton(key: ValueKey('generated-edit-$id'), tooltip: tr('Edit'), visualDensity: VisualDensity.compact, icon: const Icon(Symbols.edit, size: 16), onPressed: () => _write(null, row: row)),
            IconButton(
              key: ValueKey('generated-copy-$id'),
              tooltip: tr('Copy'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Symbols.content_copy, size: 16),
              onPressed: () => Clipboard.setData(ClipboardData(text: row.content)),
            ),
            AddToNoteMenu(canKeep: false, buttonKey: ValueKey('generated-add-$id'), onSelected: (target) => widget.onAdd(row.content, target)),
            IconButton(
              key: ValueKey('generated-delete-$id'),
              tooltip: tr('Remove it'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Symbols.delete_outline, size: 18),
              onPressed: () async {
                await widget.store.delete(widget.noteId, keptKind, id);
                _read();
              },
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _item(BuildContext context, NoteAiRow row, bool stale) {
    if (row.kind == keptKind) return _kept(context, row);
    final kind = NoteAiKind.byId(row.kind);
    if (kind == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final text = GeneratedPanel.isText(kind);
    final open = _open.contains(kind);
    return Card(
      key: ValueKey('generated-item-${kind.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          dense: true,
          leading: Icon(_icon(kind), size: 20),
          title: Text(kind.label),
          subtitle: Text.verbatim('${_when(row.createdAt)}${stale ? '  ·  ${tr('the note has changed since')}' : ''}', style: TextStyle(color: stale ? scheme.tertiary : null)),
          trailing: text ? Icon(open ? Symbols.expand_less : Symbols.expand_more) : null,
          onTap: text ? () => setState(() => open ? _open.remove(kind) : _open.add(kind)) : () => widget.onOpen(kind),
        ),
        if (text && open)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: WrittenText(row.content, key: ValueKey('generated-text-${kind.id}')),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
            if (widget.noteAi != null && kind != NoteAiKind.quiz)
              IconButton(key: ValueKey('generated-edit-${kind.id}'), tooltip: tr('Edit'), visualDensity: VisualDensity.compact, icon: const Icon(Symbols.edit, size: 16), onPressed: () => _write(kind, row: row)),
            if (text)
              IconButton(
                key: ValueKey('generated-copy-${kind.id}'),
                tooltip: tr('Copy'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Symbols.content_copy, size: 16),
                onPressed: () => Clipboard.setData(ClipboardData(text: row.content)),
              ),
            if (text) AddToNoteMenu(canKeep: false, buttonKey: ValueKey('generated-add-${kind.id}'), onSelected: (target) => (row.model == NoteAiRow.handModel ? widget.onAddOwn ?? widget.onAdd : widget.onAdd)(row.content, target, title: kind.label)),
            TextButton(key: ValueKey('generated-open-${kind.id}'), onPressed: () => widget.onOpen(kind), child: Text(text ? 'Open' : 'Open it')),
          ]),
        ),
      ]),
    );
  }
}
