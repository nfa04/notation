import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../automations/automation.dart';
import '../automations/automation_service.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/paper.dart';

/// Settings, Data: "Keep a Markdown copy in a folder". It makes (and edits, and removes) the one automation of the action
/// [AutomationAction.mirrorMarkdown] that this page owns; the Automations tab shows it like any other.
class MarkdownMirrorSettings extends StatelessWidget {
  /// The id of the rule this page keeps.
  static const ruleId = 'markdown-mirror';

  final AutomationService service;

  /// Picks a folder (tests give their own; the file picker is the default).
  final Future<String?> Function()? pickFolder;
  const MarkdownMirrorSettings({super.key, required this.service, this.pickFolder});

  Automation? get _rule => service.all.where((a) => a.id == ruleId).firstOrNull;

  Future<void> _choose() async {
    final dir = await (pickFolder != null ? pickFolder!() : FilePicker.getDirectoryPath(dialogTitle: tr('Where should the Markdown files go?')));
    if (dir == null || dir.trim().isEmpty) return;
    final rule = _rule;
    if (rule == null) {
      await service.add(Automation(id: ruleId, event: AutomationEvent.noteClosed, action: AutomationAction.mirrorMarkdown, params: {'dir': dir.trim()}));
    } else {
      await service.update(rule.copyWith(params: {...rule.params, 'dir': dir.trim()}, enabled: true));
    }
    // (a first copy right away, not at the next closing)
    await service.run(AutomationEvent.noteClosed);
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final rule = _rule;
        final dir = rule?.params['dir'] ?? '';
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Keep a Markdown copy in a folder', style: PaperSection.style(context)),
          const SizedBox(height: 8),
          Text(
            'Your notes as plain .md files in a folder you choose, in the same folders, with their pictures and PDFs next to them. It goes one way: '
            'the app writes the folder, it never reads it back, and it only changes or removes files it wrote itself. Locked notes are left out. '
            'The copy is brought up to date when you leave a note and every few hours.',
            style: muted,
          ),
          const SizedBox(height: 12),
          if (rule != null && rule.enabled) ...[
            PaperPanel(
              tinted: true,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(dir, key: const ValueKey('mirror-dir')),
                if ((rule.lastResult ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(rule.lastResult!, style: muted)),
              ]),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(key: const ValueKey('mirror-change'), onPressed: _choose, icon: const Icon(Symbols.folder_open, size: 18), label: const Text('Choose another folder...')),
              TextButton(key: const ValueKey('mirror-off'), onPressed: () => service.remove(ruleId), child: const Text('Stop keeping a copy')),
            ]),
          ] else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.icon(key: const ValueKey('mirror-on'), onPressed: _choose, icon: const Icon(Symbols.folder_copy, size: 18), label: const Text('Choose a folder...')),
            ),
          const SizedBox(height: Paper.gapS),
        ]);
      },
    );
  }
}
