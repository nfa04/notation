import 'package:flutter/material.dart' hide Text;

import '../ai/ai_service.dart';
import '../ai/note_ai.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// The length of the next summary of a note: from a few sentences to 40 % of the note (of what the model reads of it, [size]). The
/// choice is kept in [AiService.noteSummaryLength], so that every place that shows this slider shows the same one.
class SummaryLengthSlider extends StatelessWidget {
  final AiService ai;

  /// How long the note is and how much of it the model reads (null until counted).
  final ({int total, int read})? size;
  final bool enabled;

  /// Called when the person takes the slider: the note may have been read (a PDF's text, handwriting) since its size was counted.
  final VoidCallback? onTouch;

  const SummaryLengthSlider({super.key, required this.ai, required this.size, this.enabled = true, this.onTouch});

  /// The words the summary is asked to have, for [size] and the slider as it is.
  static int wordsFor(AiService ai, ({int total, int read})? size) => NoteAi.summaryWordsAt(ai.noteSummaryLength.value, size?.read ?? 0);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: ai.noteSummaryLength,
      builder: (context, t, _) {
        final basis = size?.read ?? 0;
        final words = NoteAi.summaryWordsAt(t, basis);
        // (the share is of the whole note, as the person counts it, not of the part the model reads)
        final whole = size?.total ?? 0;
        final percent = whole == 0 ? 0 : (words * 100 / whole).round();
        // (a note that is read as a few words only — its text is not read yet, or it has none — has no share worth showing)
        final label = words <= NoteAi.minSummaryWords + 20
            ? tr('A few sentences')
            : whole == 0 || percent > 100
                ? tr('About {n} words', {'n': words})
                : tr('About {n} words ({p} % of the note)', {'n': words, 'p': percent});
        final s = size;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(tr('Length of the next summary'), style: Theme.of(context).textTheme.labelMedium)),
            Text.verbatim(label, key: const ValueKey('note-ai-length-label')),
          ]),
          Slider(
            key: const ValueKey('note-ai-length'),
            value: t,
            onChangeStart: (_) => onTouch?.call(),
            onChanged: enabled ? (v) => ai.noteSummaryLength.value = v : null,
          ),
          if (s != null && s.read < s.total)
            Text(
              tr('The model reads about {read} of the {total} words of this note at once, so the length counts from that.', {'read': s.read, 'total': s.total}),
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
        ]);
      },
    );
  }
}
