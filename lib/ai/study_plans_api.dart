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
  Future<String> replanStudyPlan(String id) async {
    final p = studyPlans ?? (throw ExtensionError('Study plans cannot be changed here.'));
    final e = p.plans.where((e) => e.id == id).firstOrNull ?? (throw ExtensionError('There is no study plan with the id "$id". study.list has the ids.'));
    final proposal = await p.propose(e);
    if (!proposal.hasChanges) return 'The sessions of "${e.name}" are as they should be: nothing changed.';
    var added = 0, moved = 0;
    for (final s in proposal.sessions) {
      if (s.change == SessionChange.added) added++;
      if (s.change == SessionChange.changed) moved++;
    }
    await p.approve(proposal);
    return 'Done: the sessions of "${e.name}" were planned again ($added new, $moved changed, ${proposal.removed.length} taken away).';
  }
}
