import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/chat_scope.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// The sources of a conversation as chips under the tabs of the assistant: each switched on or off, taken away, or another one added.
class ScopeRow extends StatelessWidget {
  final AssistantChat chat;
  const ScopeRow({super.key, required this.chat});

  static String labelOf(ScopeItem item) => switch (item.kind) {
        ScopeKind.here => tr('This note'),
        ScopeKind.all => tr('All notes'),
        _ => item.title,
      };

  static IconData _icon(ScopeKind kind) => switch (kind) {
        ScopeKind.here || ScopeKind.note => Symbols.description,
        ScopeKind.course => Symbols.school,
        ScopeKind.folder => Symbols.folder,
        ScopeKind.all => Symbols.library_books,
      };

  Future<void> _add(BuildContext context) async {
    final scoping = chat.scoping!;
    final have = chat.scope!.items;
    final choices = [
      // (the open note comes first when it was taken away)
      if (scoping.here != null) scoping.start,
      ...await ScopeSource.choicesOf(scoping),
    ].where((c) => !have.any(c.same)).toList();
    if (!context.mounted) return;
    final chosen = await showDialog<ScopeItem>(
      context: context,
      builder: (context) => SimpleDialog(
        key: const ValueKey('scope-picker'),
        title: Text(tr('Add a source')),
        children: [
          for (final c in choices)
            SimpleDialogOption(
              key: ValueKey('scope-choice-${c.kind.name}-${c.id}'),
              onPressed: () => Navigator.pop(context, c),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Row(children: [Icon(_icon(c.kind), size: 18), const SizedBox(width: 8), Expanded(child: Text.verbatim(labelOf(c), overflow: TextOverflow.ellipsis))]),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    // (all notes beside a part of them would say nothing: what was on is switched off, to be switched on again)
    final rest = [for (final i in chat.scope!.items) chosen.kind == ScopeKind.all || i.kind == ScopeKind.all ? i.copyWith(on: false) : i];
    chat.scope = ChatScope([...rest, chosen]);
  }

  @override
  Widget build(BuildContext context) {
    final items = chat.scope!.items;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 4),
      child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        for (final item in items)
          InputChip(
            key: ValueKey('assistant-scope-${item.kind.name}-${item.id}'),
            avatar: item.on ? null : Icon(_icon(item.kind), size: 16),
            label: Text.verbatim(labelOf(item)),
            selected: item.on,
            onSelected: chat.busy ? null : (on) => chat.scope = ChatScope([for (final i in chat.scope!.items) i.same(item) ? i.copyWith(on: on) : i]),
            onDeleted: chat.busy || item.same(chat.scoping!.start) ? null : () => chat.scope = ChatScope([for (final i in chat.scope!.items) if (!i.same(item)) i]),
            deleteButtonTooltipMessage: tr('Remove this source'),
          ),
        IconButton(key: const ValueKey('assistant-scope-add'), icon: const Icon(Symbols.add, size: 18), tooltip: tr('Add a source'), onPressed: chat.busy ? null : () => _add(context)),
      ]),
    );
  }
}
