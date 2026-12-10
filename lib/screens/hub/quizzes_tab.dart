import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../ai/note_ai.dart';
import '../../data/note_data.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../note_ai_sheet.dart';
import 'common.dart';

/// The quizzes saved with the notes (made in a note's assistant). Answering them needs no AI.
class HubQuizzesTab extends StatefulWidget {
  final NoteRepository repository;
  final HubScope scope;

  const HubQuizzesTab({super.key, required this.repository, required this.scope});

  @override
  State<HubQuizzesTab> createState() => _HubQuizzesTabState();
}

class _HubQuizzesTabState extends State<HubQuizzesTab> {
  List<NoteAiRow>? _rows;
  var _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await widget.repository.ai.ofKind(NoteAiKind.quiz.id);
    if (mounted) setState(() => _rows = rows);
  }

  @override
  Widget build(BuildContext context) => HubList(children: [
        HubToolbar(name: 'quizzes', onSearch: (q) => setState(() => _query = q)),
        ..._list(context, widget.scope.loaded ? _rows : null),
      ]);

  List<Widget> _list(BuildContext context, List<NoteAiRow>? rows) {
    if (rows == null) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
    // (a locked note shows nothing of itself, and a deleted one is not in the list)
    final titles = {for (final n in widget.scope.notes) if (!n.locked) n.id: n.shownTitle};
    final all = [
      for (final r in rows)
        if (titles.containsKey(r.noteId) && widget.scope.hasNote(r.noteId)) (row: r, title: titles[r.noteId]!, questions: parseQuiz(r.content)),
    ]..removeWhere((q) => q.questions.isEmpty);
    if (all.isEmpty) return [HubQuiet(tr('No saved quizzes yet. Make one with Quiz in the assistant of a note.'), key: const ValueKey('hub-no-quizzes'))];
    final shown = [for (final q in all) if (hubMatches(q.title, _query)) q];
    if (shown.isEmpty) return [HubQuiet(tr('Nothing matches'))];
    return [
      for (final q in shown)
        ListTile(
          key: ValueKey('hub-quiz-${q.row.noteId}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Symbols.quiz),
          title: Text.verbatim(q.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim('${trCount(q.questions.length, '{n} question', '{n} questions')} · ${MaterialLocalizations.of(context).formatMediumDate(q.row.createdAt)}',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          trailing: const Icon(Symbols.chevron_right),
          onTap: () => showSavedQuiz(context, title: q.title, questions: q.questions),
        ),
    ];
  }
}
