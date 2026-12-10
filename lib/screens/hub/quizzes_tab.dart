import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../ai/note_ai.dart';
import '../../data/card_repository.dart';
import '../../data/learning_repository.dart';
import '../../data/note_data.dart';
import '../../data/note_repository.dart';
import '../../graph/graph_service.dart';
import '../../graph/study.dart' show Grade, gradePrompt, parseGrade;
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/course.dart';
import '../../review/mastery_repository.dart';
import '../../review/quiz.dart';
import '../note_ai_sheet.dart';
import '../quiz_editor.dart';
import '../quiz_runner.dart';
import 'common.dart';

/// The saved quizzes (written or taken over), and below them the ones kept with the notes by their assistant. Writing and answering them
/// needs no AI.
class HubQuizzesTab extends StatefulWidget {
  final NoteRepository repository;
  final HubScope scope;
  final CardRepository? cards;
  final CourseRepository? courses;
  final MasteryRepository? masteryLog;

  /// Gives the model that can mark written answers; null: they are marked by the person.
  final GraphService? graphs;
  final DateTime Function()? clock;

  const HubQuizzesTab({super.key, required this.repository, required this.scope, this.cards, this.courses, this.masteryLog, this.graphs, this.clock});

  @override
  State<HubQuizzesTab> createState() => _HubQuizzesTabState();
}

class _HubQuizzesTabState extends State<HubQuizzesTab> {
  late final _quizzes = QuizRepository(LearningRepository(widget.repository.database));
  List<NoteAiRow>? _rows;
  List<SavedQuiz>? _saved;
  StreamSubscription<void>? _changes;
  var _query = '';

  @override
  void initState() {
    super.initState();
    _changes = _quizzes.changes.listen((_) => unawaited(_loadSaved()));
    unawaited(_load());
    unawaited(_loadSaved());
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final rows = await widget.repository.ai.ofKind(NoteAiKind.quiz.id);
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _loadSaved() async {
    final saved = await _quizzes.all();
    if (mounted) setState(() => _saved = saved);
  }

  List<({String id, String name})> get _courses => [
        for (final c in widget.courses?.courses.values ?? const <Course>[])
          if (widget.scope.folderNames[c.folderId] case final name?) (id: c.folderId, name: name),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// The course filter: the quiz's course, else the notes of its questions.
  bool _inScope(SavedQuiz q) {
    if (widget.scope.all) return true;
    if (q.quiz.courseId != null) return widget.scope.hasFolder(q.quiz.courseId);
    return q.questions.any((x) => x.noteId != null && widget.scope.hasNote(x.noteId!));
  }

  QuizMarker? get _marker {
    final graphs = widget.graphs;
    if (graphs == null || !graphs.canStudy) return null;
    return (question, expected, answer) async {
      Grade? grade;
      for (var i = 0; i < 2 && grade == null; i++) {
        grade = parseGrade(await graphs.studyComplete(gradePrompt(question, expected, answer), maxTokens: 300));
      }
      return grade;
    };
  }

  Future<void> _write() async {
    final name = await askQuizName(context);
    if (name == null) return;
    final id = await _quizzes.create(name: name, courseId: widget.scope.courseId);
    if (mounted) await _edit(id);
  }

  Future<void> _edit(String id) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => QuizEditorScreen(quizzes: _quizzes, quizId: id, courses: _courses, notes: widget.scope.notes)));

  Future<void> _take(String id) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => QuizRunnerScreen(
              quizzes: _quizzes, quizId: id, cards: widget.cards, mastery: widget.masteryLog, noteTitles: widget.scope.noteTitles, marker: _marker, clock: widget.clock),
        ),
      );

  Future<void> _menu(String choice, Quiz quiz) async {
    switch (choice) {
      case 'edit':
        await _edit(quiz.id);
      case 'rename':
        final name = await askQuizName(context, initial: quiz.name);
        if (name != null) await _quizzes.rename(quiz.id, name);
      case 'delete':
        if (await confirmDeleteQuiz(context, quiz.name)) await _quizzes.delete(quiz.id);
    }
  }

  @override
  Widget build(BuildContext context) => HubList(children: [
        HubToolbar(
          name: 'quizzes',
          onSearch: (q) => setState(() => _query = q),
          newButton: HubNewButton(name: 'quizzes', ways: [(key: 'hub-new-quiz', icon: Symbols.edit, label: tr('New quiz'), onPressed: _write)]),
        ),
        ..._list(context),
      ]);

  List<Widget> _list(BuildContext context) {
    final rows = _rows, saved = _saved;
    if (!widget.scope.loaded || rows == null || saved == null) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
    // (a locked note shows nothing of itself, and a deleted one is not in the list)
    final titles = {for (final n in widget.scope.notes) if (!n.locked) n.id: n.shownTitle};
    final fromNotes = [
      for (final r in rows)
        if (titles.containsKey(r.noteId) && widget.scope.hasNote(r.noteId)) (row: r, title: titles[r.noteId]!, questions: parseQuiz(r.content)),
    ]..removeWhere((q) => q.questions.isEmpty);
    final mine = [for (final q in saved) if (_inScope(q)) q];
    if (mine.isEmpty && fromNotes.isEmpty) {
      return [HubQuiet(tr('No saved quizzes yet. Write one, or make one with Quiz in the assistant of a note.'), key: const ValueKey('hub-no-quizzes'))];
    }
    final shownMine = [for (final q in mine) if (hubMatches(q.quiz.name, _query)) q];
    final shownNotes = [for (final q in fromNotes) if (hubMatches(q.title, _query)) q];
    if (shownMine.isEmpty && shownNotes.isEmpty) return [HubQuiet(tr('Nothing matches'))];
    final quiet = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return [
      for (final q in shownMine)
        ListTile(
          key: ValueKey('hub-saved-${q.quiz.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Symbols.quiz),
          title: Text.verbatim(q.quiz.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(
              [
                trCount(q.questions.length, '{n} question', '{n} questions'),
                if (q.attempts.isNotEmpty) tr('{right} of {total} right', {'right': q.attempts.first.right, 'total': q.attempts.first.total}),
              ].join(' · '),
              maxLines: 2,
              style: quiet),
          trailing: PopupMenuButton<String>(
            key: ValueKey('hub-saved-menu-${q.quiz.id}'),
            tooltip: tr('This quiz'),
            onSelected: (v) => unawaited(_menu(v, q.quiz)),
            itemBuilder: (context) => [
              PopupMenuItem(key: const ValueKey('hub-quiz-edit'), value: 'edit', child: Text(tr('Edit'))),
              PopupMenuItem(key: const ValueKey('hub-quiz-rename'), value: 'rename', child: Text(tr('Rename'))),
              PopupMenuItem(key: const ValueKey('hub-quiz-delete'), value: 'delete', child: Text(tr('Delete'))),
            ],
          ),
          onTap: () => _take(q.quiz.id),
        ),
      if (shownMine.isNotEmpty && shownNotes.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 16, bottom: 4), child: Text.verbatim(tr('Kept with notes'), style: Theme.of(context).textTheme.titleSmall)),
      for (final q in shownNotes)
        ListTile(
          key: ValueKey('hub-quiz-${q.row.noteId}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Symbols.note_alt),
          title: Text.verbatim(q.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim('${trCount(q.questions.length, '{n} question', '{n} questions')} · ${MaterialLocalizations.of(context).formatMediumDate(q.row.createdAt)}', style: quiet),
          trailing: const Icon(Symbols.chevron_right),
          onTap: () => showSavedQuiz(context, title: q.title, questions: q.questions),
        ),
    ];
  }
}
