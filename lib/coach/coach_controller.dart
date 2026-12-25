/// The walk through a note: which page is in front, what the coach says about it (made when the page comes, the next one ahead), what
/// was asked and answered. Sparse slides that follow each other are gone through as one group, with one lesson and one check. It shows
/// nothing; the panel listens to it.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../ai/ai_prompt.dart';
import '../ai/text_provider.dart';
import '../graph/study.dart';
import '../util/user_message.dart';
import 'coach_lesson.dart';
import 'coach_state.dart';
import 'slide_classifier.dart';

/// Slides with fewer words than this are sparse; a group of them has at most [_groupPages] pages and [_groupWords] words.
const _sparseWords = 40, _groupPages = 4, _groupWords = 150;

/// A short heading that opens a part ("Part 2: Genetics").
final _dividerHeading = RegExp(
  r'^(?:part|chapter|section|module|unit|lecture|teil|kapitel|abschnitt|vorlesung|chapitre|partie|secci[oó]n)(?![\p{L}\p{N}])',
  caseSensitive: false,
  unicode: true,
);

typedef CoachModel = Future<String> Function(AiPrompt prompt, {AiCancel? cancel});

/// A topic or section of the note that the coach can focus on or jump to.
class CoachTopicOption {
  final String title;
  final int? fromPage, toPage;
  final Set<int>? pages;

  const CoachTopicOption({required this.title, this.fromPage, this.toPage, this.pages});
}

/// What the coach needs of the note and the AI.
class CoachSource {
  /// The text of each page, by page.
  final Future<List<String>> Function() pages;

  /// Null: there is no model to ask now.
  final CoachModel? Function() model;

  /// The pictures of a page for a model that can see them; empty: it cannot, or there are none.
  final Future<List<AiImage>> Function(int page) images;

  /// Whether a page has visuals (diagrams, images, strokes) worth keeping even if its text is short.
  final Future<bool> Function(int page)? hasVisuals;

  /// Whether something was added on a page (strokes, pictures): such a page is not grouped with others. Null: [hasVisuals] says it (every
  /// page of a PDF has visuals, so an editor has to tell the two apart).
  final Future<bool> Function(int page)? hasAdditions;

  const CoachSource({required this.pages, required this.model, this.images = _noImages, this.hasVisuals, this.hasAdditions});

  static Future<List<AiImage>> _noImages(int page) async => const [];
}

/// Why a page has no lesson.
enum CoachGap { none, noModel, thin, failed }

class CoachController extends ChangeNotifier {
  final CoachSource source;
  final CoachStore store;

  /// The initial pages gone through (a session's part); null: all of the note.
  final (int, int)? range;

  /// Called once per page check when the person picks an option (true: right, false: wrong).
  final Future<void> Function(int page, bool correct)? onCheckAnswered;

  final List<CoachTopicOption> topics;

  bool _autoSkip;
  String? _focusTopic;
  final bool _focusPassed;
  bool _focusOnlyMatching = false;
  (int, int)? _activeRange;
  CoachDepth _depth;
  final bool _depthPassed;

  CoachController(
    this.source,
    this.store, {
    this.range,
    bool autoSkip = false,
    String? focusTopic,
    CoachDepth? depth,
    this.topics = const [],
    this.onCheckAnswered,
  })  : _autoSkip = autoSkip,
        _focusTopic = focusTopic != null && focusTopic.trim().isNotEmpty ? focusTopic.trim() : null,
        _focusPassed = focusTopic != null,
        _activeRange = range,
        _depth = depth ?? CoachDepth.standard,
        _depthPassed = depth != null;

  List<String> _texts = const [];
  List<int> _allPages = const [];
  List<int> _pages = const [];
  final Map<int, SlideClassification> _classifications = {};
  List<int> _lastSkipped = const [];

  /// The pages of the walk in the groups they are taught in (most are one page), and which group each page is in.
  List<List<int>> _groups = const [];
  Map<int, int> _groupAt = const {};
  final Set<int> _groupable = {}, _dividers = {};

  /// The group in front, and the page of it that is looked at.
  int _at = 0, _view = 0;
  bool _loaded = false, _finished = false, _reachedEnd = false, _disposed = false;

  /// The lessons being made, by the first page of their group, with what stops each.
  final _making = <int, (Future<void>, AiCancel)>{};
  final _gaps = <int, (CoachGap, String)>{};

  bool get loaded => _loaded;

  /// Past the last page: the recap is shown.
  bool get finished => _finished;

  /// Whether the walk got to its end once, also when a page was looked at again since.
  bool get reachedEnd => _reachedEnd;
  int get pageCount => _pages.length;

  /// The place in the walk (from 0): that of the first page of the group in front.
  int get at => _groups.isEmpty ? 0 : _pages.indexOf(_groups[_at].first);

  /// The page of the note in front (the first of its group); null: nothing to go through.
  int? get page => _groups.isEmpty ? null : _groups[_at].first;

  /// The pages taught together with the one in front (one, but for sparse slides).
  List<int> get group => _groups.isEmpty ? const [] : List.unmodifiable(_groups[_at]);

  /// The page of the group in front that is looked at.
  int? get viewed => _groups.isEmpty ? null : _view;

  /// The pages taught together with [page].
  List<int> groupOf(int page) {
    final i = _groupAt[page];
    return i == null ? [page] : _groups[i];
  }

  /// What the group of [page] says (the text of the page, when it is alone).
  String groupText(int page) => groupOf(page).map(textOf).join('\n\n');

  /// Looks at [page] of the group in front.
  void look(int page) {
    if (page == _view || !group.contains(page)) return;
    _view = page;
    notifyListeners();
  }

  /// All pages of the note within the base [range], including skipped ones (for the slide navigator).
  List<int> get allPages => List.unmodifiable(_allPages);

  bool get autoSkip => _autoSkip;
  CoachDepth get depth => _depth;
  String? get focusTopic => _focusTopic;
  bool get focusOnlyMatching => _focusOnlyMatching;
  (int, int)? get activeRange => _activeRange;

  /// Pages automatically skipped by the most recent navigation step.
  List<int> get lastSkipped => List.unmodifiable(_lastSkipped);

  /// Distinct non-empty reasons for [lastSkipped] slides.
  List<String> get lastSkippedReasons => {
        for (final p in _lastSkipped)
          if (classificationOf(p).reason.isNotEmpty) classificationOf(p).reason,
      }.toList();

  /// How many pages in the active walk are classified as non-important (would be auto-skipped).
  int get skippedCount => _pages.where((p) => !classificationOf(p).important).length;

  SlideClassification classificationOf(int page) =>
      _classifications[page] ?? classifySlide(textOf(page), page: page, totalPages: _texts.length);

  String textOf(int page) => page >= 0 && page < _texts.length ? _texts[page] : '';
  String keyOf(int page) => coachPageKey(groupText(page), groupOf(page).first, focusTopic: _focusTopic ?? '', depth: _depth);
  CoachPageState stateOf(int page) => store.page(keyOf(page));
  CoachLesson? lessonOf(int page) => stateOf(page).lesson;

  /// Whether the lesson of [page] is being made.
  bool making(int page) => _making.containsKey(groupOf(page).first);
  (CoachGap, String) gapOf(int page) => _gaps[groupOf(page).first] ?? (CoachGap.none, '');

  /// Reads the pages and goes to where the person was (or to [at], a page of the note).
  Future<void> load({int? at}) async {
    final texts = await source.pages();
    await store.load();
    if (_disposed) return;
    _texts = texts;
    if (!_focusPassed && store.focusTopic != null) _focusTopic = store.focusTopic;
    if (!_depthPassed) _depth = store.depth;

    final (from, to) = range ?? (0, texts.length - 1);
    _allPages = [for (var p = math.max(0, from); p <= math.min(texts.length - 1, to); p++) p];
    _classifications.clear();
    _groupable.clear();
    _dividers.clear();
    for (final p in _allPages) {
      final text = textOf(p);
      final words = classifySlide(text, page: p, totalPages: texts.length).wordCount;
      var visuals = false, added = false;
      if (source.hasVisuals != null && (text.trim().length < 200 || words < _sparseWords)) {
        try {
          visuals = await source.hasVisuals!(p);
        } catch (_) {}
      }
      if (source.hasAdditions != null && words < _sparseWords) {
        try {
          added = await source.hasAdditions!(p);
        } catch (_) {
          added = true;
        }
      } else {
        added = visuals;
      }
      if (_disposed) return;
      _classifications[p] = classifySlide(text, page: p, totalPages: texts.length, hasVisuals: visuals);
      // (a page with next to no words that is a picture may be a diagram: it stands alone)
      if (words < _sparseWords && !added && !(words < 8 && visuals)) _groupable.add(p);
      // (a divider starts a new group, also where the visuals of a PDF page keep it from being classified as one)
      // (one of under 8 words is classified as thin before it is looked at as a divider)
      final kind = classifySlide(text, page: p, totalPages: texts.length).kind;
      if (kind == SlideKind.divider || kind == SlideKind.thin && _dividerHeading.hasMatch(text.trim())) _dividers.add(p);
    }

    _rebuildActivePages();
    final want = at ?? store.place;
    final explicitAt = at != null;
    var i = want == null ? 0 : _groupAt[want] ?? 0;
    _lastSkipped = const [];
    if (_autoSkip && !explicitAt && _groups.isNotEmpty) {
      var j = i;
      while (j < _groups.length && !_important(j)) {
        j++;
      }
      if (j < _groups.length) {
        _lastSkipped = _pagesOfGroups(i, j);
        i = j;
      }
    }
    _at = i;
    _loaded = true;
    _arrive(view: explicitAt && want != null && _groupAt[want] == i ? want : null);
  }

  bool _important(int group) => classificationOf(_groups[group].first).important;

  List<int> _pagesOfGroups(int from, int to) => [for (var i = from; i < to; i++) ..._groups[i]];

  /// Puts the pages of the walk into groups: sparse pages that follow each other (and would not be skipped) are one, up to
  /// [_groupPages] pages and [_groupWords] words; a divider starts a new one.
  void _regroup() {
    final groups = <List<int>>[];
    var words = 0;
    bool joins(int p) => _groupable.contains(p) && (!_autoSkip || classificationOf(p).important);
    for (final p in _pages) {
      final w = classificationOf(p).wordCount;
      final last = groups.lastOrNull;
      if (last != null && last.last == p - 1 && joins(last.last) && joins(p) && !_dividers.contains(p) && last.length < _groupPages && words + w <= _groupWords) {
        last.add(p);
        words += w;
      } else {
        groups.add([p]);
        words = w;
      }
    }
    _groups = groups;
    _groupAt = {for (final (i, g) in groups.indexed) for (final p in g) p: i};
  }

  void _rebuildActivePages() {
    if (_texts.isEmpty) {
      _pages = const [];
      _regroup();
      return;
    }
    final (from, to) = _activeRange ?? range ?? (0, _texts.length - 1);
    final scoped = [for (var p = math.max(0, from); p <= math.min(_texts.length - 1, to); p++) p];
    if (_focusOnlyMatching && _focusTopic != null && _focusTopic!.isNotEmpty) {
      final words = RegExp(r'[\p{L}\p{N}]{3,}', unicode: true)
          .allMatches(_focusTopic!.toLowerCase())
          .map((m) => m[0]!)
          .toList();
      if (words.isNotEmpty) {
        final matched = [
          for (final p in scoped)
            if (words.any((w) => textOf(p).toLowerCase().contains(w))) p,
        ];
        if (matched.isNotEmpty) {
          _pages = matched;
          _regroup();
          return;
        }
      }
    }
    _pages = scoped;
    _regroup();
  }

  int? _nextIndex(int from) {
    for (var i = from + 1; i < _groups.length; i++) {
      if (!_autoSkip || _important(i)) return i;
    }
    return null;
  }

  int? _prevIndex(int from) {
    for (var i = from - 1; i >= 0; i--) {
      if (!_autoSkip || _important(i)) return i;
    }
    return null;
  }

  void next() {
    if (_finished || _groups.isEmpty) return;
    final target = _nextIndex(_at);
    if (target == null) {
      _finished = true;
      _reachedEnd = true;
      _lastSkipped = _pagesOfGroups(_at + 1, _groups.length);
      // (a walk that was finished starts over)
      unawaited(store.setPlace(_pages.first));
      _stop(const {});
      notifyListeners();
      return;
    }
    _lastSkipped = _pagesOfGroups(_at + 1, target);
    _at = target;
    _arrive();
  }

  void back() {
    if (_finished) {
      _finished = false;
      _lastSkipped = const [];
      if (_autoSkip && _groups.isNotEmpty && !_important(_at)) {
        final prev = _prevIndex(_at);
        if (prev != null) _at = prev;
      }
    } else {
      final target = _prevIndex(_at);
      if (target == null) {
        if (_at > 0) {
          _lastSkipped = const [];
          _at--;
        } else {
          return;
        }
      } else {
        _lastSkipped = _pagesOfGroups(target + 1, _at);
        _at = target;
      }
    }
    _arrive();
  }

  /// Goes to the group of [page] of the note and looks at that page (even if classified non-important).
  void goTo(int page) {
    var i = _groupAt[page];
    if (i == null && _allPages.contains(page)) {
      _activeRange = range;
      _focusOnlyMatching = false;
      _stop(const {});
      _rebuildActivePages();
      i = _groupAt[page];
    }
    if (i == null) return;
    _at = i;
    _finished = false;
    _lastSkipped = const [];
    _arrive(view: page);
  }

  /// Turns auto-skip of non-important slides on or off.
  void setAutoSkip(bool enabled) {
    if (_autoSkip == enabled) return;
    final current = viewed;
    _autoSkip = enabled;
    _lastSkipped = const [];
    if (!_loaded) {
      notifyListeners();
      return;
    }
    // (what is skipped is not grouped, so the groups may be others now)
    _stop(const {});
    _gaps.clear();
    _regroup();
    _at = current == null ? 0 : _groupAt[current] ?? 0;
    if (_finished) {
      notifyListeners();
      return;
    }
    if (_autoSkip && _groups.isNotEmpty && !_important(_at)) {
      final target = _nextIndex(_at);
      if (target != null) {
        _lastSkipped = _pagesOfGroups(_at, target);
        _at = target;
        _arrive();
        return;
      }
    }
    _arrive(view: current);
  }

  /// Changes explanation depth (quick, standard, deep).
  void setDepth(CoachDepth value) {
    if (_depth == value) return;
    _depth = value;
    unawaited(store.setPreferences(depth: value));
    _stop(const {});
    _gaps.clear();
    if (_loaded && !_finished) {
      _arrive();
    } else {
      notifyListeners();
    }
  }

  /// Sets or clears the focus topic, optional page range, and whether to restrict to matching slides only.
  void setFocus({String? topic, (int, int)? range, bool onlyMatching = false}) {
    final cleaned = topic?.trim();
    final nextTopic = cleaned == null || cleaned.isEmpty ? null : cleaned;
    final nextRange = range ?? this.range;
    final nextMatching = nextTopic != null && onlyMatching;
    final changed = nextTopic != _focusTopic || nextRange != _activeRange || nextMatching != _focusOnlyMatching;
    if (!changed) return;
    final currentPage = viewed;
    _focusTopic = nextTopic;
    _activeRange = nextRange;
    _focusOnlyMatching = nextMatching;
    _lastSkipped = const [];
    unawaited(store.setPreferences(focusTopic: _focusTopic, clearFocus: _focusTopic == null));
    _stop(const {});
    _gaps.clear();
    if (!_loaded) {
      notifyListeners();
      return;
    }
    _rebuildActivePages();
    _finished = false;
    var i = currentPage == null ? 0 : _groupAt[currentPage] ?? 0;
    if (_autoSkip && _groups.isNotEmpty && !_important(i)) {
      final target = _nextIndex(i);
      if (target != null) {
        _lastSkipped = _pagesOfGroups(i, target);
        i = target;
      }
    }
    _at = i;
    _arrive(view: currentPage != null && _groupAt[currentPage] == i ? currentPage : null);
  }

  void _arrive({int? view}) {
    final page = this.page;
    if (page != null) {
      _view = view ?? page;
      final state = stateOf(page);
      final known = state.on.containsAll(group);
      if (!state.visited || !known) {
        state.visited = true;
        state.on.addAll(group);
        unawaited(store.save(keyOf(page)));
      }
      unawaited(store.setPlace(page));
      final nextIdx = _nextIndex(_at);
      final ahead = nextIdx == null ? null : _groups[nextIdx].first;
      _stop({page, ?ahead});
      // (one after the other: a model on the device answers one thing at a time)
      unawaited(_lesson(page).then((_) async {
        if (!_disposed && !_finished && this.page == page && ahead != null) await _lesson(ahead);
      }));
    }
    notifyListeners();
  }

  void _stop(Set<int> keep) {
    for (final MapEntry(:key, :value) in _making.entries.toList()) {
      if (keep.contains(key)) continue;
      value.$2.cancel();
      _making.remove(key);
    }
  }

  Future<void> _lesson(int page) {
    if (lessonOf(page) != null) return Future.value();
    final running = _making[page];
    if (running != null) return running.$1;
    final cancel = AiCancel();
    final done = Completer<void>();
    _making[page] = (done.future, cancel);
    _gaps.remove(page);
    unawaited(_make(page, cancel).whenComplete(() {
      if (identical(_making[page]?.$2, cancel)) _making.remove(page);
      done.complete();
      if (!_disposed) notifyListeners();
    }));
    return done.future;
  }

  Future<void> _make(int page, AiCancel cancel) async {
    try {
      final pages = List.of(groupOf(page)), key = keyOf(page), state = stateOf(page);
      final text = groupText(page);
      final thin = isThinPage(text);
      final model = source.model();
      if (model == null) {
        _gaps[page] = (thin ? CoachGap.thin : CoachGap.noModel, '');
        return;
      }
      // (a picture is only worth its cost where the words say little)
      final images = [
        for (final p in pages)
          if (textOf(p).length < 400) ...await source.images(p),
      ];
      if (cancel.cancelled || _disposed) return;
      if (thin && images.isEmpty) {
        _gaps[page] = (CoachGap.thin, '');
        return;
      }
      final prevIdx = _prevIndex(_groupAt[page] ?? 0);
      final prompt = lessonPrompt(
        pageText: text,
        page: page,
        outline: outlineOf(_texts),
        previous: prevIdx == null ? '' : lessonOf(_groups[prevIdx].first)?.remember ?? '',
        focusTopic: _focusTopic ?? '',
        depth: _depth,
        group: [for (final p in pages) (p, textOf(p))],
      ).withImages(images);
      final reply = await model(prompt, cancel: cancel);
      if (cancel.cancelled || _disposed) return;
      final lesson = parseLesson(reply);
      if (lesson == null) {
        _gaps[page] = (CoachGap.failed, '');
        return;
      }
      state.lesson = lesson;
      await store.save(key);
    } catch (e) {
      if (!cancel.cancelled) _gaps[page] = (CoachGap.failed, userMessage(e));
    }
  }

  /// Tries the page in front again after it failed (or a model became ready).
  void retry() {
    final page = this.page;
    if (page == null) return;
    _gaps.remove(page);
    unawaited(_lesson(page));
    notifyListeners();
  }

  bool _retelling = false;
  bool get retelling => _retelling;

  /// What the last try to say a page again failed with, and what that page went by; it is told until the next try.
  (String, String)? _retellFailed;

  /// Why [page] could not be said again (empty: the model gave no answer); null: it could, or was not asked for.
  String? retellFailed(int page) => _retellFailed?.$1 == keyOf(page) ? _retellFailed!.$2 : null;

  /// Says the page in front again, [how] asked.
  Future<void> retell(CoachRetelling how) async {
    final page = this.page, model = source.model();
    if (page == null || model == null || _retelling) return;
    final lesson = lessonOf(page);
    if (lesson == null) return;
    // (the depth or the topic may be changed while the model answers: this belongs to the explanation it was asked about)
    final key = keyOf(page), state = stateOf(page);
    _retelling = true;
    _retellFailed = null;
    notifyListeners();
    try {
      final reply = await model(retellPrompt(how, pageText: groupText(page), explanation: lesson.explanation, focusTopic: _focusTopic ?? ''));
      final said = reply.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
      if (_disposed) return;
      if (said.isEmpty) {
        _retellFailed = (key, '');
        return;
      }
      final more = state.more..add(said);
      if (more.length > 4) more.removeAt(0);
      await store.save(key);
    } catch (e) {
      _retellFailed = (key, userMessage(e));
    } finally {
      _retelling = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> answerCheck(int page, int option) async {
    final state = stateOf(page);
    final first = state.picked == null;
    state.picked = option;
    notifyListeners();
    await store.save(keyOf(page));
    if (first && onCheckAnswered != null) {
      final check = state.lesson?.check;
      if (check != null) await onCheckAnswered!(page, option == check.answer);
    }
  }

  Future<void> addQuestion(int page, String question, [String answer = '']) async {
    stateOf(page).questions.add(CoachQuestion(question, answer));
    if (!_disposed) notifyListeners();
    await store.save(keyOf(page));
  }

  /// The pages gone through that have something to say in the recap (of a group, the first).
  List<int> get taught => [for (final g in _groups) if (stateOf(g.first).visited && (lessonOf(g.first) != null || stateOf(g.first).questions.isNotEmpty)) g.first];

  /// Pages whose check was answered wrongly.
  List<int> get missedPages => [for (final g in _groups) if (stateOf(g.first).missed) g.first];

  /// What a quiz at the end is asked about: the pages gone through, what was asked about or missed first.
  List<StudyFact> facts(String noteId) {
    final first = <StudyFact>[], rest = <StudyFact>[];
    for (final p in taught) {
      final state = stateOf(p), lesson = state.lesson;
      for (final q in state.questions) {
        if (q.answer.isNotEmpty) first.add(StudyFact(q.question, q.answer, noteId: noteId, page: p));
      }
      if (lesson == null) continue;
      final fact = StudyFact(lesson.remember, lesson.explanation, noteId: noteId, page: p);
      (state.missed ? first : rest).add(fact);
    }
    return [...first, ...rest];
  }

  @override
  void dispose() {
    _disposed = true;
    _stop(const {});
    super.dispose();
  }
}
