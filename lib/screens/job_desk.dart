/// What the screens of the jobs work with: the runner and what a made thing is opened with. Built from the services of the app.
library;

import '../ai/ai_service.dart';
import '../ai/study_makers.dart';
import '../ai/student_context.dart';
import '../ai/text_provider.dart';
import '../app/app_services.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../jobs/job_runner.dart';
import '../l10n/language.dart';
import '../review/course.dart';
import '../review/mastery_repository.dart';
import '../review/mock_exam.dart';
import '../review/mock_paper.dart';
import '../review/quiz.dart';
import '../review/study_planner.dart';

class JobDesk {
  final JobRunner runner;
  final AppStudyMakers makers;
  final AiService ai;
  final NoteRepository notes;
  final CardRepository cards;
  final StudyPlanner? planner;
  final MasteryRepository? mastery;
  final CourseRepository? courses;
  final PaperReader? papers;

  /// Opens a note at a page (from zero); null: no way there from here.
  final void Function(String noteId, int? page)? openNote;

  /// Tells what time it is (tests move it).
  final DateTime Function() now;

  JobDesk({required this.runner, required this.makers, required this.ai, required this.notes, required this.cards, this.planner, this.mastery, this.courses, this.papers, this.openNote, DateTime Function()? now})
      : now = now ?? DateTime.now;

  /// Null where the app has no jobs (no cards, or no AI).
  static JobDesk? of(AppServices app, {void Function(String noteId, int? page)? openNote}) {
    final runner = app.jobs, makers = app.makers;
    return runner == null || makers == null
        ? null
        : JobDesk(runner: runner, makers: makers, ai: app.ai!, notes: app.repository, cards: app.cards!, planner: app.planner, mastery: app.mastery, courses: app.courses, papers: app.papers, openNote: openNote);
  }

  QuizRepository get quizzes => QuizRepository(LearningRepository(notes.database));
  MockExamRepository get exams => makers.exams;

  /// Whether what a step reads is sent off the device.
  bool get sends {
    final p = ai.provider;
    return p is OffDevice && (p as OffDevice).sendsOffDevice;
  }

  /// Fires when a note was locked or opened again.
  Stream<void> get lockChanges => notes.locks.hidden.changes;

  /// The notes that may be named now, with their titles on one line each (null: all of them), in the order of [ids].
  Future<Map<String, String>> titles([Set<String>? ids]) async {
    final all = {for (final n in await notes.listNotes()) if (!n.locked) n.id: n.title};
    final open = await makers.readable({...ids ?? all.keys});
    return {
      for (final id in ids ?? all.keys)
        if (open.contains(id)) id: StudentContextSource.oneLine(all[id] ?? '').isEmpty ? tr('Untitled') : StudentContextSource.oneLine(all[id]!),
    };
  }
}
