import 'package:flutter/material.dart' hide Text;

import '../ai/ai_service.dart';
import '../ai/note_ai.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// The length of the next summary of a note, from [NoteAi.minSummaryWords] to [NoteAi.maxSummaryWords] words. The choice is kept in
/// [AiService.noteSummaryLength], so that every place that shows this slider shows the same one.
class SummaryLengthSlider extends StatelessWidget {
  final AiService ai;
  final bool enabled;

  const SummaryLengthSlider({super.key, required this.ai, this.enabled = true});

  /// The words the summary is asked to have, for the slider as it is.
  static int wordsFor(AiService ai) => NoteAi.summaryWordsAt(ai.noteSummaryLength.value);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: ai.noteSummaryLength,
      builder: (context, t, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(tr('Length of the next summary'), style: Theme.of(context).textTheme.labelMedium)),
          Text.verbatim(tr('About {n} words', {'n': NoteAi.summaryWordsAt(t)}), key: const ValueKey('note-ai-length-label')),
        ]),
        Slider(
          key: const ValueKey('note-ai-length'),
          value: t,
          onChanged: enabled ? (v) => ai.noteSummaryLength.value = v : null,
        ),
      ]),
    );
  }
}
