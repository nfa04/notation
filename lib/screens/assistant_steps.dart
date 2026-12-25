import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/line_diff.dart';
import '../ai/note_agent.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// What the assistant does on the way to an answer: a line for each thing (the one running with a spinner), a card for what it asks
/// leave for. Once the answer is there, what only read or was only said folds into one line; what changed something, did not work out,
/// was refused or waits for leave is always shown.
class AssistantSteps extends StatelessWidget {
  final AssistantChat chat;
  final ChatMessage message;

  /// Where the message is in the conversation (for the keys).
  final int index;

  /// Whether the answer is there.
  final bool done;

  /// Whether the folded lines are opened, and the tap that opens or closes them.
  final bool open;
  final VoidCallback onToggle;

  const AssistantSteps({super.key, required this.chat, required this.message, required this.index, required this.done, required this.open, required this.onToggle});

  static bool _folds(AgentStep s) => s.reads && s.state == AgentStepState.done;

  @override
  Widget build(BuildContext context) {
    final steps = message.steps;
    final folding = done && steps.any(_folds);
    final looked = folding ? steps.where((s) => _folds(s) && !s.isNote).length : 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (folding) _fold(context, looked),
      for (var j = 0; j < steps.length; j++)
        if (!folding || open || !_folds(steps[j]))
          steps[j].state == AgentStepState.asking ? _card(context, steps[j], j) : _line(context, steps[j], j),
    ]);
  }

  /// The one line what only read folds into.
  Widget _fold(BuildContext context, int looked) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        key: ValueKey('agent-fold-$index'),
        onTap: onToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(open ? Symbols.expand_more : Symbols.chevron_right, size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Flexible(
              child: Text.verbatim(
                looked == 0 ? tr('What it said on the way') : trCount(looked, 'Looked at 1 thing', 'Looked at {n} things'),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  /// One thing the assistant did or is doing; the words it wrote between its calls are a plain line.
  Widget _line(BuildContext context, AgentStep step, int j) {
    final scheme = Theme.of(context).colorScheme;
    final key = ValueKey('agent-step-$index-$j');
    if (step.isNote) {
      return Padding(
        key: key,
        padding: const EdgeInsets.only(bottom: 6),
        child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
      );
    }
    final (icon, color) = _sign(scheme, step.state);
    final detail = step.state == AgentStepState.refused ? null : step.action.detail;
    final preview = step.preview;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            // (nothing runs any more once the answer is there)
            child: step.state == AgentStepState.running && !done
                ? const SizedBox(width: 16, height: 16, child: Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator.adaptive(strokeWidth: 2)))
                : Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
        if (detail != null || (preview != null && preview.lines.isNotEmpty) || step.result.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (detail != null) _detail(context, detail),
              if (preview != null && preview.lines.isNotEmpty) _diff(context, preview, '$index-$j'),
              if (step.result.isNotEmpty) _result(context, step.result),
            ]),
          ),
      ]),
    );
  }

  static (IconData, Color) _sign(ColorScheme scheme, AgentStepState state) => switch (state) {
        AgentStepState.asking => (Symbols.help_outline, scheme.primary),
        AgentStepState.running => (Symbols.more_horiz, scheme.onSurfaceVariant),
        AgentStepState.done => (Symbols.check_circle_outline, scheme.primary),
        AgentStepState.refused => (Symbols.block, scheme.onSurfaceVariant),
        AgentStepState.failed => (Symbols.error_outline, scheme.error),
      };

  Widget _detail(BuildContext context, String detail) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 140),
          child: SingleChildScrollView(child: SelectableText(detail, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant))),
        ),
      );

  Widget _result(BuildContext context, String result) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text.verbatim(result, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
      );

  /// The lines a change would make different: what goes, what comes, a little of what is around them.
  Widget _diff(BuildContext context, AgentPreview preview, String key) {
    final scheme = Theme.of(context).colorScheme;
    final mono = (Theme.of(context).textTheme.bodySmall ?? const TextStyle()).copyWith(fontFamily: 'monospace');
    Widget line(DiffLine l) {
      final (mark, background, color) = switch (l.kind) {
        DiffKind.added => ('+', scheme.primary.withValues(alpha: 0.16), scheme.onSurface),
        DiffKind.removed => ('-', scheme.error.withValues(alpha: 0.16), scheme.onSurface),
        DiffKind.same => (' ', null, scheme.onSurfaceVariant),
        DiffKind.gap => (' ', null, scheme.onSurfaceVariant),
      };
      return Container(
        color: background,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text.verbatim(
          l.kind == DiffKind.gap ? '  ... ${tr('{n} more lines', {'n': l.text})}' : '$mark ${l.text.isEmpty ? ' ' : l.text}',
          style: mono.copyWith(color: color),
        ),
      );
    }

    return Padding(
      key: ValueKey('agent-diff-$key'),
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(4)),
        constraints: const BoxConstraints(maxHeight: 180),
        child: SingleChildScrollView(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final l in preview.lines) line(l)]))),
      ),
    );
  }

  /// What waits for leave, with the buttons that give it.
  Widget _card(BuildContext context, AgentStep step, int j) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = _sign(scheme, step.state);
    final detail = step.action.detail;
    final permission = step.permission ?? step.tool?.permission;
    return Container(
      key: ValueKey('agent-step-$index-$j'),
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.primary),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
        if (detail != null) _detail(context, detail),
        if (step.preview != null && step.preview!.lines.isNotEmpty) _diff(context, step.preview!, '$index-$j'),
        if (step.result.isNotEmpty) _result(context, step.result),
        if (permission != null) ...[
          const SizedBox(height: 6),
          Text.verbatim(agentQuestion(permission), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 6),
          if (chat.asksEachTurn(permission))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text.verbatim(tr('Your other notes would be sent to {name}', {'name': chat.cloud!.destination}), key: const ValueKey('agent-cloud-note'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          Wrap(spacing: 6, runSpacing: 4, children: [
            FilledButton(
              key: const ValueKey('agent-allow'),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              onPressed: () => chat.decide(AgentChoice.once),
              child: Text(chat.asksEachTurn(permission) ? 'Allow once' : 'Allow'),
            ),
            if (!chat.asksEachTurn(permission))
              OutlinedButton(
                key: const ValueKey('agent-allow-chat'),
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                onPressed: () => chat.decide(AgentChoice.always),
                child: const Text('Allow for this chat'),
              ),
            TextButton(
              key: const ValueKey('agent-deny'),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              onPressed: () => chat.decide(AgentChoice.deny),
              child: const Text('Don\'t allow'),
            ),
          ]),
        ],
      ]),
    );
  }
}
