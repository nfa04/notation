// The four jobs that are ready made: what is known in, a list of steps out. No model chooses anything here, and nothing is read: a step
// that makes no sense with what is known is left out.
import '../ai/student_context.dart' show WeakPlace;
import '../ai/study_makers.dart';
import '../l10n/language.dart';
import 'job.dart';

const _cards = 20, _quiz = 10, _shortQuiz = 5, _examMinutes = 60, _examQuestions = 12;

/// The notes of [weak] that are among [notes] (null: all of them), the weakest first.
Set<String> _weakNotes(List<WeakPlace> weak, [Set<String>? notes]) => {
      for (final w in [...weak]..sort((a, b) => a.recall.compareTo(b.recall)))
        if (notes == null || notes.contains(w.noteId)) w.noteId,
    };

/// An exam day that is still to come: sessions can be proposed up to it.
bool _ahead(DateTime? day, DateTime now) => day != null && day.isAfter(DateTime(now.year, now.month, now.day));

StudyJob? _job(JobKind kind, DateTime now, String title, List<JobStep> steps) =>
    steps.isEmpty ? null : StudyJob(id: '${kind.name}-${now.microsecondsSinceEpoch}', title: title, kind: kind, steps: steps, startedAt: now);

JobStep _step(MakerKind kind, Set<String> notes, {int? count, int? minutes, String? title, DateTime? day, String? label}) =>
    JobStep(MakerCall(kind: kind, noteIds: notes, count: count, minutes: minutes, title: title, day: day), label: label ?? makerName(kind));

/// Prepare for an exam: the weak places, a study guide, flashcards, a quiz on the weak notes, a practice exam, study sessions until
/// [examDay]. [course]: what the exam is in, when known. Null without notes.
StudyJob? examJob({required DateTime now, required Set<String> notes, String course = '', DateTime? examDay, List<WeakPlace> weak = const []}) {
  if (notes.isEmpty) return null;
  final shaky = _weakNotes(weak, notes);
  final name = course.trim().isEmpty ? null : course.trim();
  // (a call takes so much of a title: a longer one would not be read back)
  final short = name == null || name.length <= MakerCall.maxTitle ? name : name.substring(0, MakerCall.maxTitle);
  return _job(JobKind.exam, now, name == null ? tr('Prepare for an exam') : tr('Prepare for an exam: {name}', {'name': name}), [
    _step(MakerKind.weak, notes),
    _step(MakerKind.guide, notes, title: short),
    _step(MakerKind.cards, notes, count: _cards),
    if (shaky.isNotEmpty) _step(MakerKind.quiz, shaky, count: _quiz, label: tr('Make a quiz on the weak notes')),
    _step(MakerKind.exam, notes, count: notes.length.clamp(_examQuestions, 20), minutes: _examMinutes, title: short),
    if (_ahead(examDay, now)) _step(MakerKind.sessions, notes, title: short, day: examDay),
  ]);
}

/// Catch up on a lecture: a summary, flashcards and a short quiz of its notes.
StudyJob? lectureJob({required DateTime now, required Set<String> notes, String title = ''}) => notes.isEmpty
    ? null
    : _job(JobKind.lecture, now, title.trim().isEmpty ? tr('Catch up on a lecture') : tr('Catch up on a lecture: {name}', {'name': title.trim()}), [
        _step(MakerKind.summary, notes),
        _step(MakerKind.cards, notes, count: _cards),
        _step(MakerKind.quiz, notes, count: _shortQuiz, label: tr('Make a short quiz')),
      ]);

/// Turn a note into a study set: a study guide, flashcards, a quiz.
StudyJob? studySetJob({required DateTime now, required String noteId, String title = ''}) => noteId.isEmpty
    ? null
    : _job(JobKind.studySet, now, title.trim().isEmpty ? tr('Turn this note into a study set') : tr('Study set: {name}', {'name': title.trim()}), [
        _step(MakerKind.guide, {noteId}),
        _step(MakerKind.cards, {noteId}, count: _cards),
        _step(MakerKind.quiz, {noteId}, count: _quiz),
      ]);

/// The weekly review: the weak places, a quiz on them, and study sessions when an exam is ahead. [notes]: those of the week.
StudyJob? weeklyJob({required DateTime now, Set<String> notes = const {}, List<WeakPlace> weak = const [], DateTime? examDay}) {
  // (the weak places of the week; without the notes of the week, all of them)
  final shaky = _weakNotes(weak, notes.isEmpty ? null : notes);
  final all = notes.isEmpty ? shaky : notes;
  if (all.isEmpty) return null;
  return _job(JobKind.weekly, now, tr('Weekly review'), [
    _step(MakerKind.weak, all),
    if (shaky.isNotEmpty) _step(MakerKind.quiz, shaky, count: _quiz, label: tr('Make a quiz on the weak notes')),
    if (_ahead(examDay, now)) _step(MakerKind.sessions, all, day: examDay),
  ]);
}
