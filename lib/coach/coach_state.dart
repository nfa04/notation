/// Where the coach is in a note and what was said, asked and answered there: rows of the group `coach:<noteId>` of `learning_items`,
/// so that it can be gone on with on another device. A page's row goes by the text of the page, so that moving pages keeps it and a
/// changed page is taught again. Nothing is written for a locked note (see [CoachStore.memory]).
library;

import '../automations/note_sorter.dart';
import '../data/learning_repository.dart';
import 'coach_lesson.dart';

const _maxAnswer = 4000, _maxQuestions = 12;

class CoachQuestion {
  final String question, answer;
  const CoachQuestion(this.question, [this.answer = '']);
}

class CoachPageState {
  CoachLesson? lesson;
  final List<CoachQuestion> questions;

  /// The option picked for the check; null: not answered.
  int? picked;

  /// Whether the page was in front (a page taught ahead was not).
  bool visited;

  /// What was said in other words or by example, after the explanation.
  final List<String> more;
  CoachPageState({this.lesson, List<CoachQuestion>? questions, this.picked, this.visited = false, List<String>? more})
      : questions = questions ?? [],
        more = more ?? [];

  /// Whether the check was answered wrongly.
  bool get missed => picked != null && lesson?.check != null && picked != lesson!.check!.answer;

  Map<String, Object?> toJson() => {
        'l': ?lesson?.toJson(),
        if (questions.isNotEmpty) 'q': [for (final q in questions) [q.question, q.answer]],
        'p': ?picked,
        if (visited) 'v': true,
        if (more.isNotEmpty) 'm': more,
      };

  static CoachPageState fromJson(Map<String, Object?> j) => CoachPageState(
        lesson: CoachLesson.fromJson(j['l']),
        questions: [
          if (j['q'] case final List list)
            for (final q in list)
              if (q is List && q.length == 2) CoachQuestion('${q[0]}', '${q[1]}'),
        ],
        picked: j['p'] is int ? j['p'] as int : null,
        visited: j['v'] == true,
        more: [if (j['m'] case final List list) for (final m in list) '$m'],
      );
}

/// What a page goes by: its text, or (a page with next to none) its number.
String coachPageKey(String text, int page) => isThinPage(text) ? 'p$page' : 't${NoteSorter.hashOf(text.trim()).toRadixString(36)}';

class CoachStore {
  final LearningRepository? _repo;
  final String noteId;
  final _pages = <String, CoachPageState>{};
  int? _place;

  CoachStore(LearningRepository repository, this.noteId) : _repo = repository;

  /// Keeps nothing (a locked note).
  CoachStore.memory(this.noteId) : _repo = null;

  String get _group => LearningRepository.coachGroup(noteId);

  Future<void> load() async {
    final repo = _repo;
    if (repo == null) return;
    for (final item in await repo.list(_group)) {
      final key = item.id.substring(_group.length + 1);
      if (item.kind == 'place') {
        _place = item.data['page'] is int ? item.data['page'] as int : null;
      } else {
        _pages[key] = CoachPageState.fromJson(item.data);
      }
    }
  }

  /// The page that was last in front; null: none yet.
  int? get place => _place;

  CoachPageState page(String key) => _pages.putIfAbsent(key, CoachPageState.new);

  Future<void> setPlace(int page) async {
    if (_place == page) return;
    _place = page;
    await _repo?.putCoach(noteId, 'place', {'page': page}, id: '$_group:place');
  }

  Future<void> save(String key) async {
    final state = _pages[key];
    if (_repo == null || state == null) return;
    if (state.questions.length > _maxQuestions) state.questions.removeRange(0, state.questions.length - _maxQuestions);
    for (final (i, q) in state.questions.indexed) {
      if (q.answer.length > _maxAnswer) state.questions[i] = CoachQuestion(q.question, q.answer.substring(0, _maxAnswer));
    }
    await _repo.putCoach(noteId, 'page', state.toJson(), id: '$_group:$key');
  }
}
