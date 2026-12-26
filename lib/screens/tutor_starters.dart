import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/student_context.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';

enum TutorStarterKind { fading, exam, cards, checkWork, askPage }

/// A way to start with the tutor: what was picked, the question it asks and, when it is about a page of the open note, that page.
@immutable
class TutorStarter {
  final TutorStarterKind kind;
  final String question;

  /// Zero-based.
  final int? page;

  const TutorStarter(this.kind, this.question, {this.page});
}

/// What the tutor can be asked to start with, from what it knows. Without that: a question about this page, and checking one's work.
class TutorStarters extends StatelessWidget {
  final StudentContext context;
  final String? noteId;

  /// The page shown, zero-based.
  final int? page;
  final bool canCheckWork;

  /// Whether the review of the due cards can be opened from here; else it is not offered.
  final bool canReview;
  final ValueChanged<TutorStarter> onPick;

  const TutorStarters({super.key, required this.context, this.noteId, this.page, this.canCheckWork = false, this.canReview = true, required this.onPick});

  /// The place to go over: this page, else a page of this note, else the weakest.
  WeakPlace? get _fading {
    final here = [for (final w in context.weak) if (w.noteId == noteId) w];
    return here.where((w) => w.page == page).firstOrNull ?? here.firstOrNull ?? context.weak.firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final known = this.context;
    final rows = <Widget>[];
    final fading = _fading;
    if (fading case final w?) {
      final here = w.noteId == noteId;
      final thisPage = here && w.page != null && w.page == page;
      final recall = tr('recall {n} %', {'n': (w.recall * 100).round()});
      final where = w.page == null ? w.title : tr('{title}, page {n}', {'title': w.title, 'n': w.page! + 1});
      final title = thisPage
          ? tr('This page is fading. Go over it?')
          : (here && w.page != null ? tr('Page {n} is fading. Go over it?', {'n': w.page! + 1}) : tr('“{title}” is fading. Go over it?', {'title': w.title}));
      final question = w.page == null ? tr('Go over "{title}" with me: ask me about it.', {'title': w.title}) : tr('Go over page {n} of "{title}" with me: ask me about it.', {'title': w.title, 'n': w.page! + 1});
      rows.add(_row(context, TutorStarter(TutorStarterKind.fading, question, page: here ? w.page : null), Symbols.history, title, '$where, $recall'));
    }
    // (nothing is said to be fading on this page: it can still be asked about)
    if (noteId != null && !(fading != null && fading.noteId == noteId && fading.page == page)) {
      rows.add(_row(context, TutorStarter(TutorStarterKind.askPage, tr('Ask me about this page.'), page: page), Symbols.quiz, tr('Ask me about this page'), tr('One question at a time')));
    }
    if (known.exam case final e?) {
      final title = e.days == 0 ? tr('Exam today: what is weak?') : (e.days == 1 ? tr('Exam tomorrow: what is weak?') : tr('Exam in {n} days: what is weak?', {'n': e.days}));
      rows.add(_row(context, TutorStarter(TutorStarterKind.exam, tr('Ask me about what is weak for the exam "{name}".', {'name': e.name})), Symbols.event, title, e.name));
    }
    final due = known.dueHere > 0 ? known.dueHere : known.due;
    if (canReview && due > 0) {
      rows.add(_row(
        context,
        TutorStarter(TutorStarterKind.cards, tr('Go through the cards that are due with me.')),
        Symbols.style,
        trCount(due, '{n} card is due. Do it here?', '{n} cards are due. Do them here?'),
        known.dueHere > 0 ? tr('From this note') : tr('From the notes this chat may read'),
      ));
    }
    if (canCheckWork) {
      rows.add(_row(context, TutorStarter(TutorStarterKind.checkWork, tr('Check my work on this page'), page: page), Symbols.rule, tr('Check my work on this page'), tr('Line by line, with marks in the margin')));
    }
    return DecoratedBox(
      decoration: BoxDecoration(border: rows.isEmpty ? null : Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
  }

  Widget _row(BuildContext context, TutorStarter starter, IconData icon, String title, String line) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('tutor-starter-${starter.kind.name}'),
        onTap: () => onPick(starter),
        child: Container(
          constraints: const BoxConstraints(minHeight: 62),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant))),
          child: Row(children: [
            Icon(icon, size: 20, color: muted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(title, style: theme.textTheme.bodyMedium),
                Text.verbatim(line, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
              ]),
            ),
            const SizedBox(width: Paper.gapM),
            Icon(Symbols.chevron_right, size: 18, color: muted),
          ]),
        ),
      ),
    );
  }
}
