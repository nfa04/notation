import '../util/user_message.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../ai/ai_service.dart';
import '../ai/note_ai.dart';
import '../ai/text_provider.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../graph/study.dart' show Grade, gradePrompt, parseGrade;
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/mastery_repository.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart';
import '../review/quiz_import.dart';
import '../style/platform_dialog.dart';
import 'quiz_runner.dart';

/// Marks written answers with [model]; null: there is none and the person marks them.
QuizMarker? quizMarker(QuizModel? model) {
  if (model == null) return null;
  return (question, expected, answer) async {
    Grade? grade;
    for (var i = 0; i < 2 && grade == null; i++) {
      grade = parseGrade(await model(gradePrompt(question, expected, answer), maxTokens: 600));
    }
    return grade;
  };
}

/// The one way every quiz is started (the hub's Quizzes tab, a note's AI sheet, the graph's study, the guided sessions): opens [QuizRunnerScreen]
/// on the saved quiz [quizId] (or on [unsaved], a quiz that is only taken). How it went is kept the same way wherever it was started from.
Future<void> pushQuizRunner(BuildContext context,
        {required QuizRepository quizzes,
        required String quizId,
        CardRepository? cards,
        MasteryRepository? mastery,
        Map<String, String> noteTitles = const {},
        QuizMarker? marker,
        DateTime Function()? clock,
        SavedQuiz? unsaved,
        bool startAtOnce = false,
        Set<String> noCards = const {},
        VoidCallback? onFinished}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizRunnerScreen(
            quizzes: quizzes, quizId: quizId, cards: cards, mastery: mastery, noteTitles: noteTitles, marker: marker, clock: clock, unsaved: unsaved, startAtOnce: startAtOnce, noCards: noCards, onFinished: onFinished),
      ),
    );

/// The quiz kept with a note ([row]) in the runner: taken over as a saved quiz first. The one of a locked note is only shown, nothing of it
/// or of how it went is kept.
Future<void> openNoteQuiz(BuildContext context, {required NoteRepository notes, required NoteAiRow row, required String title, CardRepository? cards, AiService? ai}) async {
  final quizzes = QuizRepository(LearningRepository(notes.database));
  final id = await importNoteQuiz(quizzes, notes, row, revive: true);
  final titles = {for (final n in await notes.listNotes()) n.id: n.shownTitle};
  final provider = ai?.provider;
  final QuizModel? model = provider == null || provider.state != ProviderState.ready ? null : (p, {maxTokens = 900, cancel}) => AiService.completeWhole(provider, p, maxTokens: maxTokens, cancel: cancel);
  if (!context.mounted) return;
  if (id != null) {
    return pushQuizRunner(context, quizzes: quizzes, quizId: id, cards: cards, mastery: cards == null ? null : MasteryRepository(notes.database), noteTitles: titles, marker: quizMarker(model));
  }
  final asked = parseQuiz(row.content);
  if (asked.isEmpty) return;
  final questions = [
    for (final (i, q) in asked.indexed) QuizItem(id: '$i', type: QuizType.choice, prompt: q.question, options: q.choices, correct: [q.answer], explanation: q.why),
  ];
  await pushQuizRunner(context, quizzes: quizzes, quizId: '', unsaved: SavedQuiz(Quiz(id: '', name: title, origin: Quiz.fromNote), questions, const []));
}

/// Runs [work] behind a dialog that can stop it. Null: it was stopped, or it failed (and the dialog said why).
Future<T?> runQuizWork<T>(BuildContext context, Future<T> Function(AiCancel cancel) work) =>
    showDialog<T>(context: context, barrierDismissible: false, builder: (_) => _WorkDialog<T>(work));

class _WorkDialog<T> extends StatefulWidget {
  final Future<T> Function(AiCancel cancel) work;
  const _WorkDialog(this.work);

  @override
  State<_WorkDialog<T>> createState() => _WorkDialogState<T>();
}

class _WorkDialogState<T> extends State<_WorkDialog<T>> {
  final _cancel = AiCancel();
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final out = await widget.work(_cancel);
      if (mounted && !_cancel.cancelled) Navigator.pop(context, out);
    } catch (e) {
      if (mounted && !_cancel.cancelled) setState(() => _error = userMessage(e));
    }
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        content: _error != null
            ? Text.verbatim(_error!, key: const ValueKey('study-error'))
            : Row(mainAxisSize: MainAxisSize.min, children: [
                const CircularProgressIndicator.adaptive(),
                const SizedBox(width: 16),
                Flexible(child: Text.verbatim(tr('The AI is writing...'))),
              ]),
        actions: [
          TextButton(
            key: const ValueKey('study-stop'),
            onPressed: () {
              _cancel.cancel();
              Navigator.pop(context);
            },
            child: Text(_error != null ? 'Close' : 'Stop'),
          ),
        ],
      );
}
