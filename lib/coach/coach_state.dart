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

  /// The pages of the note this was in front for (a group of sparse slides has several; pages that read the same share a row).
  final Set<int> on;
  CoachPageState({this.lesson, List<CoachQuestion>? questions, this.picked, this.visited = false, List<String>? more, Set<int>? on})
      : questions = questions ?? [],
        more = more ?? [],
        on = on ?? {};

  /// Whether the check was answered wrongly.
  bool get missed => picked != null && lesson?.check != null && picked != lesson!.check!.answer;

  Map<String, Object?> toJson() => {
        'l': ?lesson?.toJson(),
        if (questions.isNotEmpty) 'q': [for (final q in questions) [q.question, q.answer]],
        'p': ?picked,
        if (visited) 'v': true,
        if (more.isNotEmpty) 'm': more,
        if (on.isNotEmpty) 'g': on.toList()..sort(),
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
        on: {if (j['g'] case final List list) for (final p in list) if (p is int) p},
      );
}

/// The pages a row of [key] was in front for: those kept in it, else (a page that goes by its number) that number; none when it goes by
/// its text and was made before the pages were kept.
Set<int> _pagesOf(String key, CoachPageState state) {
  if (state.on.isNotEmpty) return state.on;
  final number = RegExp(r'^p(\d+)(?::|$)').firstMatch(key)?[1];
  return number == null ? const {} : {int.parse(number)};
}

/// What a page goes by: its text, or (a page with next to none) its number.
String coachPageKey(String text, int page, {String focusTopic = '', CoachDepth depth = CoachDepth.standard}) {
  final base = isThinPage(text) ? 'p$page' : 't${NoteSorter.hashOf(text.trim()).toRadixString(36)}';
  final focus = focusTopic.trim();
  if (focus.isEmpty && depth == CoachDepth.standard) return base;
  final d = depth == CoachDepth.standard ? '' : ':d${depth.name[0]}';
  final f = focus.isEmpty ? '' : ':f${NoteSorter.hashOf(focus.toLowerCase()).toRadixString(36)}';
  return '$base$d$f';
}

class CoachNoteProgress {
  final String noteId;
  final int lastPage;
  final int visitedCount;
  final int missedCount;
  final String? focusTopic;
  final int updatedAt;
  const CoachNoteProgress({
    required this.noteId,
    required this.lastPage,
    required this.visitedCount,
    required this.missedCount,
    this.focusTopic,
    required this.updatedAt,
  });
}

class CoachStore {
  final LearningRepository? _repo;
  final String noteId;
  final _pages = <String, CoachPageState>{};
  int? _place;
  String? _focusTopic;
  CoachDepth _depth = CoachDepth.standard;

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
        _focusTopic = item.data['f'] is String && (item.data['f'] as String).trim().isNotEmpty ? (item.data['f'] as String).trim() : null;
        _depth = CoachDepth.values.where((d) => d.name == item.data['d']).firstOrNull ?? CoachDepth.standard;
      } else {
        _pages[key] = CoachPageState.fromJson(item.data);
      }
    }
  }

  /// The page that was last in front; null: none yet.
  int? get place => _place;

  /// The topic the coach is focused on; null: general.
  String? get focusTopic => _focusTopic;

  /// The explanation depth preference.
  CoachDepth get depth => _depth;

  Map<String, Object?> _placeData() => {
        'page': ?_place,
        if (_focusTopic != null && _focusTopic!.isNotEmpty) 'f': _focusTopic,
        if (_depth != CoachDepth.standard) 'd': _depth.name,
      };

  CoachPageState page(String key) => _pages.putIfAbsent(key, CoachPageState.new);

  Future<void> setPlace(int page, {String? focusTopic, bool clearFocus = false, CoachDepth? depth}) async {
    final nextFocus = clearFocus
        ? null
        : focusTopic == null
            ? _focusTopic
            : (focusTopic.trim().isEmpty ? null : focusTopic.trim());
    final nextDepth = depth ?? _depth;
    if (_place == page && nextFocus == _focusTopic && nextDepth == _depth) return;
    _place = page;
    _focusTopic = nextFocus;
    _depth = nextDepth;
    await _repo?.putCoach(noteId, 'place', _placeData(), id: '$_group:place');
  }

  Future<void> setPreferences({String? focusTopic, bool clearFocus = false, CoachDepth? depth}) async {
    final nextFocus = clearFocus
        ? null
        : focusTopic == null
            ? _focusTopic
            : (focusTopic.trim().isEmpty ? null : focusTopic.trim());
    final nextDepth = depth ?? _depth;
    if (nextFocus == _focusTopic && nextDepth == _depth) return;
    _focusTopic = nextFocus;
    _depth = nextDepth;
    await _repo?.putCoach(noteId, 'place', _placeData(), id: '$_group:place');
  }

  static Future<List<CoachNoteProgress>> listActive(LearningRepository repo) async {
    final groups = await repo.groups(prefix: LearningRepository.coachPrefix);
    final out = <CoachNoteProgress>[];
    for (final g in groups) {
      final noteId = g.substring(LearningRepository.coachPrefix.length);
      final items = await repo.list(g);
      int? lastPage;
      String? focusTopic;
      final visitedPages = <int>{};
      var unplaced = 0; // (rows that do not say which pages they are)
      var missedCount = 0;
      var updatedAt = 0;
      for (final item in items) {
        if (item.updatedAt > updatedAt) updatedAt = item.updatedAt;
        if (item.kind == 'place') {
          if (item.data['page'] is int) lastPage = item.data['page'] as int;
          final f = item.data['f'];
          focusTopic = f is String && f.trim().isNotEmpty ? f.trim() : null;
        } else if (item.kind == 'page') {
          final state = CoachPageState.fromJson(item.data);
          if (state.visited) {
            final pages = _pagesOf(item.id.substring(g.length + 1), state);
            pages.isEmpty ? unplaced++ : visitedPages.addAll(pages);
          }
          if (state.missed) missedCount++;
        }
      }
      final visitedCount = visitedPages.length + unplaced;
      if (visitedCount == 0 && lastPage == null) continue;
      out.add(CoachNoteProgress(
        noteId: noteId,
        lastPage: lastPage ?? 0,
        visitedCount: visitedCount,
        missedCount: missedCount,
        focusTopic: focusTopic,
        updatedAt: updatedAt,
      ));
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  static Future<({int visited, int missed, List<CoachPageState> pages})> summaryOf(LearningRepository repo, String noteId) async {
    final items = await repo.list(LearningRepository.coachGroup(noteId), kind: 'page');
    final pages = <CoachPageState>[];
    var visited = 0;
    var missed = 0;
    for (final item in items) {
      final state = CoachPageState.fromJson(item.data);
      pages.add(state);
      if (state.visited) visited++;
      if (state.missed) missed++;
    }
    return (visited: visited, missed: missed, pages: pages);
  }

  /// The pages of the note that were in front, as far as the rows say (what was made before they were kept goes by the text only).
  static Future<Set<int>> visitedPages(LearningRepository repo, String noteId) async {
    final group = LearningRepository.coachGroup(noteId);
    final out = <int>{};
    for (final item in await repo.list(group, kind: 'page')) {
      final state = CoachPageState.fromJson(item.data);
      if (state.visited) out.addAll(_pagesOf(item.id.substring(group.length + 1), state));
    }
    return out;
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
