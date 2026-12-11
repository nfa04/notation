import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/learning_repository.dart';
import '../../data/note_repository.dart';
import '../../graph/graph_service.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/course.dart';
import '../../review/mastery_repository.dart';
import '../../review/quiz.dart';
import '../../review/quiz_import.dart';
import '../quiz_editor.dart';
import '../quiz_generate_dialog.dart';
import '../quiz_launch.dart';
import '../quiz_runner.dart';
import 'common.dart';

/// The saved quizzes (written, generated, or taken over from the ones the notes' assistant keeps); those made for study sessions and maps
/// are folded away below the others. Writing and answering them needs no AI.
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
  List<SavedQuiz>? _saved;
  var _imported = false;
  StreamSubscription<void>? _changes;
  var _query = '';

  @override
  void initState() {
    super.initState();
    _changes = _quizzes.changes.listen((_) => unawaited(_loadSaved()));
    unawaited(_load());
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  /// Takes over the quizzes kept with notes first, so that they are in the list.
  Future<void> _load() async {
    try {
      await importNoteQuizzes(_quizzes, widget.repository);
    } catch (e) {
      debugPrint('taking over the quizzes of the notes failed: $e'); // (the saved ones are listed all the same)
    }
    _imported = true;
    await _loadSaved();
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

  QuizMarker? get _marker => widget.graphs?.canStudy == true ? quizMarker(widget.graphs!.studyComplete) : null;

  Future<void> _generate() async {
    final id = await showQuizGenerator(context, repository: widget.repository, graphs: widget.graphs!, scope: widget.scope, cards: widget.cards);
    if (id != null && mounted) await _edit(id);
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
          newButton: HubNewButton(name: 'quizzes', ways: [
            (key: 'hub-new-quiz', icon: Symbols.edit, label: tr('New quiz'), onPressed: _write),
            if (widget.graphs?.canStudy == true) (key: 'hub-generate-quiz', icon: Symbols.auto_awesome, label: tr('Generate a quiz'), onPressed: _generate),
          ]),
        ),
        ..._list(context),
      ]);

  List<Widget> _list(BuildContext context) {
    final saved = _saved;
    if (!widget.scope.loaded || !_imported || saved == null) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
    // (a locked note shows nothing of itself: not what was made of it either)
    final locked = {for (final n in widget.scope.notes) if (n.locked) n.id};
    final mine = [
      for (final q in saved)
        if (_inScope(q) && (q.quiz.origin == Quiz.hand || !q.questions.any((x) => locked.contains(x.noteId)))) q,
    ];
    if (mine.isEmpty) return [HubQuiet(tr('No saved quizzes yet. Write one, or make one with Quiz in the assistant of a note.'), key: const ValueKey('hub-no-quizzes'))];
    final shown = [for (final q in mine) if (hubMatches(q.quiz.name, _query)) q];
    if (shown.isEmpty) return [HubQuiet(tr('Nothing matches'))];
    bool made(SavedQuiz q) => q.quiz.origin == Quiz.plan || q.quiz.origin == Quiz.graph;
    final sessions = [for (final q in shown) if (made(q)) q];
    return [
      for (final q in shown)
        if (!made(q)) _tile(context, q),
      if (sessions.isNotEmpty)
        ExpansionTile(
          // (open while searching, so that what was found shows)
          key: ValueKey('hub-quizzes-made-${_query.trim().isNotEmpty}'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 4),
          shape: const Border(),
          initiallyExpanded: _query.trim().isNotEmpty,
          title: Text.verbatim('${tr('From study sessions and maps')} (${sessions.length})', style: Theme.of(context).textTheme.titleSmall),
          children: [for (final q in sessions) _tile(context, q)],
        ),
    ];
  }

  Widget _tile(BuildContext context, SavedQuiz q) => ListTile(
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
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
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
      );
}
