import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/ai_service.dart';
import '../ai/own_actions.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';

/// The person's own actions on a selection (a name and what the model is asked to do), made and changed here; the card beside a selection
/// lists them under "More".
class OwnActionsSettings extends StatelessWidget {
  final AiService ai;

  const OwnActionsSettings({super.key, required this.ai});

  Future<void> _edit(BuildContext context, OwnAction? action) async {
    final made = await showDialog<OwnAction>(context: context, builder: (_) => _OwnActionDialog(action: action));
    if (made == null) return;
    final all = [...ai.ownActions];
    final at = all.indexWhere((a) => a.id == made.id);
    if (at < 0) {
      all.add(made);
    } else {
      all[at] = made;
    }
    await ai.setOwnActions(all);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: ai,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your own actions on a selection', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text('A name and what the AI is to do with the selected passage. They are listed under "More" beside a selection.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        for (final a in ai.ownActions)
          ListTile(
            key: ValueKey('own-action-${a.id}'),
            contentPadding: EdgeInsets.zero,
            title: Text.verbatim(a.name),
            subtitle: Text.verbatim(a.prompt, maxLines: 2, overflow: TextOverflow.ellipsis),
            onTap: () => _edit(context, a),
            trailing: IconButton(
              key: ValueKey('own-action-delete-${a.id}'),
              tooltip: tr('Delete'),
              icon: const Icon(Symbols.delete_outline),
              onPressed: () => ai.setOwnActions([for (final other in ai.ownActions) if (other.id != a.id) other]),
            ),
          ),
        TextButton.icon(key: const ValueKey('own-action-add'), onPressed: () => _edit(context, null), icon: const Icon(Symbols.add), label: const Text('New action')),
      ]),
    );
  }
}

class _OwnActionDialog extends StatefulWidget {
  final OwnAction? action;
  const _OwnActionDialog({this.action});

  @override
  State<_OwnActionDialog> createState() => _OwnActionDialogState();
}

class _OwnActionDialogState extends State<_OwnActionDialog> {
  late final _name = TextEditingController(text: widget.action?.name);
  late final _prompt = TextEditingController(text: widget.action?.prompt);

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _name.text.trim().isNotEmpty && _prompt.text.trim().isNotEmpty;
    return PlatformAlertDialog(
      title: Text(widget.action == null ? 'New action' : 'Edit action'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              key: const ValueKey('own-action-name'),
              controller: _name,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Name')),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('own-action-prompt'),
              controller: _prompt,
              minLines: 3,
              maxLines: 8,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('What should the AI do with the passage?')),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('own-action-save'),
          onPressed: !ready
              ? null
              : () => Navigator.pop(context, OwnAction(id: widget.action?.id ?? '${DateTime.now().microsecondsSinceEpoch}', name: _name.text.trim(), prompt: _prompt.text.trim())),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
