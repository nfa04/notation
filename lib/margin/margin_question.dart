import 'package:material_symbols_icons/symbols.dart';

import '../ink/question_mark.dart';
import '../l10n/language.dart' show tr;
import 'package:notation_content/models/canvas_models.dart';
import 'margin_marks.dart';

/// The mark of a "?" written by hand beside something (see [findQuestionMarks]): a tap asks about what is beside it. Found in the
/// strokes, with nothing kept: it goes when the ink is erased or undone, and is there on every device that has the ink.
class QuestionMarks implements MarginProvider {
  /// Whether the person turned them on (off until they do, with the other ways of the pen).
  final bool Function() enabled;

  /// The strokes of each page that are shown.
  final Map<int, Iterable<DrawingStroke>> Function() strokes;

  /// Asks about what is beside [mark] on [page].
  final void Function(QuestionMark mark, int page) ask;

  QuestionMarks({required this.enabled, required this.strokes, required this.ask});

  final PageQuestionMarks _found = PageQuestionMarks();

  @override
  String get kind => 'question';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() {
    if (!enabled()) return const [];
    final pages = strokes();
    _found.keepOnly(pages.keys);
    return [
      for (final e in pages.entries)
        for (final q in _found.of(e.key, e.value.toList()))
          MarginMark(
            kind: kind,
            id: 'question:${q.hook.id}',
            page: e.key,
            block: 'question:${q.hook.id}',
            bounds: q.bounds,
            icon: Symbols.question_mark,
            tone: MarkTone.active,
            label: tr('Question: ask about what is beside it'),
            attention: true,
            onTap: () => ask(q, e.key),
          ),
    ];
  }
}
