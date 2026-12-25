import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// The last question as a field, to change it and ask it again. Its pictures and the passage it is about stay in view; Escape leaves it
/// as it was, and Enter does what it does in the field the questions are asked in.
class QuestionEditor extends StatelessWidget {
  final ChatMessage question;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onCancel, onSend;

  const QuestionEditor({super.key, required this.question, required this.controller, required this.focusNode, required this.onCancel, required this.onSend});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onCancel},
      child: Container(
        width: double.infinity,
        margin: const EdgeInsetsDirectional.only(bottom: 8, start: 24),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (question.images.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final img in question.images) ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.memory(img.bytes, height: 72, fit: BoxFit.cover)),
              ]),
            ),
          if (question.quote case final q? when !q.isEmpty)
            Container(
              key: const ValueKey('assistant-edit-quote'),
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsetsDirectional.only(start: 8),
              decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outline, width: 2))),
              child: Text.verbatim(q.quote, maxLines: 4, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          TextField(
            key: const ValueKey('assistant-edit-input'),
            controller: controller,
            focusNode: focusNode,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => onSend(),
            decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(spacing: 6, runSpacing: 4, alignment: WrapAlignment.end, children: [
              TextButton(key: const ValueKey('assistant-edit-cancel'), onPressed: onCancel, child: Text(tr('Cancel'))),
              FilledButton(key: const ValueKey('assistant-edit-send'), onPressed: onSend, child: Text(tr('Send'))),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The questions the person could ask next, under the last answer. A long one wraps.
class NextQuestions extends StatelessWidget {
  final List<String> questions;

  /// Asks one; null: nothing can be asked now.
  final ValueChanged<String>? onAsk;

  const NextQuestions({super.key, required this.questions, this.onAsk});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (var i = 0; i < questions.length; i++)
            ActionChip(
              key: ValueKey('assistant-next-$i'),
              // (a chip keeps its label to one line unless the text says otherwise)
              label: Text.verbatim(questions[i], softWrap: true, maxLines: 8, overflow: TextOverflow.ellipsis),
              onPressed: onAsk == null ? null : () => onAsk!(questions[i]),
            ),
        ]),
      );
}

/// Back down to what is being written, when the person has scrolled up from it.
class ToLatestButton extends StatelessWidget {
  final VoidCallback onPressed;
  const ToLatestButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      key: const ValueKey('assistant-latest'),
      tooltip: tr('To the latest'),
      style: IconButton.styleFrom(backgroundColor: scheme.surface, side: BorderSide(color: scheme.outlineVariant)),
      icon: const Icon(Symbols.keyboard_arrow_down, size: 20),
      onPressed: onPressed,
    );
  }
}
