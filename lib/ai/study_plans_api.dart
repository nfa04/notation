import '../extensions/extension_host.dart';
import '../review/study_planner.dart';

/// The study plans of the person, for the assistant: beside a note and for all notes alike.
mixin StudyPlansApi on ExtensionApi {
  /// Null: there are none to look at here.
  StudyPlanner? get studyPlans;

  static String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Future<List<Map<String, Object?>>> listStudyPlans() async {
    final p = studyPlans ?? (throw ExtensionError('Study plans cannot be looked at here.'));
    final now = DateTime.now();
    return [
      for (final e in p.plans)
        {
          'id': e.id,
          'name': e.name,
          'exam': _day(e.exam),
          'learned': (e.learned * 100).round(),
          'next': [
            for (final s in e.sessions.where((s) => !s.gone && s.report == null && !s.credited && s.session.start.isAfter(now)).take(3))
              '${_day(s.session.start)} ${s.title}',
          ],
          'needsALook': p.attentionOf(e.id).any,
        },
    ];
  }

  @override
  Future<String> replanStudyPlan(String id, {String? exam}) async {
    final p = studyPlans ?? (throw ExtensionError('Study plans cannot be changed here.'));
    var e = p.plans.where((e) => e.id == id).firstOrNull ?? (throw ExtensionError('There is no study plan with the id "$id". study.list has the ids.'));
    var examMoved = '';
    if (exam != null) {
      final on = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(exam) ? DateTime.tryParse(exam) : null;
      if (on == null || _day(on) != exam) throw ExtensionError('"$exam" is no day: write it like 2026-12-24.');
      if (exam.compareTo(_day(DateTime.now())) < 0) throw ExtensionError('$exam is in the past: today is ${_day(DateTime.now())}.');
      if (exam != _day(e.exam)) {
        e = e.copyWith(exam: on);
        examMoved = 'The exam of "${e.name}" is on $exam now. ';
      }
    }
    final proposal = await p.propose(e);
    if (!proposal.hasChanges && examMoved.isEmpty) return 'The sessions of "${e.name}" are as they should be: nothing changed.';
    var added = 0, moved = 0;
    for (final s in proposal.sessions) {
      if (s.change == SessionChange.added) added++;
      if (s.change == SessionChange.changed) moved++;
    }
    await p.approve(proposal);
    return '${examMoved}Done: the sessions of "${e.name}" were planned again ($added new, $moved changed, ${proposal.removed.length} taken away).';
  }
}
