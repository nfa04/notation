import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../mcp/mcp_approvals.dart';

/// Asks the person in the app's window before an AI agent deletes something (see [McpApprover]): a card that looks like the one the
/// assistant's agent mode shows for a permission, with the agent's name, the tool and what it is about.
class WindowMcpApprover implements McpApprover {
  /// The context of something in the window that can show a dialog; null when there is no window to ask in.
  final BuildContext? Function() context;

  /// How long the card stays before it answers "no" itself.
  final Duration timeout;

  WindowMcpApprover(this.context, {this.timeout = const Duration(minutes: 2)});

  @override
  Future<McpDecision> ask(McpApprovalRequest request) async {
    final at = context();
    if (at == null || !at.mounted) return McpDecision.deny;
    final answer = Completer<McpDecision>();
    Timer(timeout, () {
      if (!answer.isCompleted) answer.complete(McpDecision.deny);
    });
    // (the dialog is closed when the answer comes from the time running out, too)
    unawaited(showDialog<void>(
      context: at,
      barrierDismissible: false,
      builder: (dialog) {
        answer.future.then((_) {
          if (dialog.mounted) Navigator.of(dialog).maybePop();
        });
        return Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(padding: const EdgeInsets.all(12), child: McpApprovalCard(request: request, onDecided: (d) {
              if (!answer.isCompleted) answer.complete(d);
            })),
          ),
        );
      },
    ));
    return answer.future;
  }
}

/// The card: what the agent wants, and the three answers. It has the look of a step of the assistant's agent mode that waits for leave.
class McpApprovalCard extends StatelessWidget {
  final McpApprovalRequest request;
  final void Function(McpDecision) onDecided;

  const McpApprovalCard({super.key, required this.request, required this.onDecided});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final target = request.target;
    return Container(
      key: const ValueKey('mcp-approval'),
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: scheme.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: scheme.primary)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Symbols.help_outline, size: 16, color: scheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text.verbatim(
              target == null
                  ? tr('{client} asks to run {tool}.', {'client': request.client, 'tool': request.tool})
                  : tr('{client} asks to run {tool} on {target}.', {'client': request.client, 'tool': request.tool, 'target': target}),
              key: const ValueKey('mcp-approval-text'),
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Text('This removes or overwrites content and cannot be undone from the note\'s history.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, children: [
          FilledButton(
            key: const ValueKey('mcp-allow-once'),
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onPressed: () => onDecided(McpDecision.once),
            child: const Text('Allow once'),
          ),
          OutlinedButton(
            key: const ValueKey('mcp-allow-client'),
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onPressed: () => onDecided(McpDecision.forClient),
            child: const Text('Allow for this agent until it disconnects'),
          ),
          TextButton(
            key: const ValueKey('mcp-deny'),
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onPressed: () => onDecided(McpDecision.deny),
            child: const Text('Deny'),
          ),
        ]),
      ]),
    );
  }
}
