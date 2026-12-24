/// The walk through a note: which page is in front, what the coach says about it (made when the page comes, the next one ahead), what
/// was asked and answered. It shows nothing; the panel listens to it.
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

  const CoachSource({required this.pages, required this.model, this.images = _noImages, this.hasVisuals});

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
  int _at = 0;
  bool _loaded = false, _finished = false, _disposed = false;

  /// The lessons being made, by page, with what stops each.
  final _making = <int, (Future<void>, AiCancel)>{};
  final _gaps = <int, (CoachGap, String)>{};

  bool get loaded => _loaded;

  /// Past the last page: the recap is shown.
  bool get finished => _finished;
  int get pageCount => _pages.length;

  /// The place in the walk (from 0).
  int get at => _at;

  /// The page of the note in front; null: nothing to go through.
  int? get page => _pages.isEmpty ? null : _pages[_at];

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
  String keyOf(int page) => coachPageKey(textOf(page), page, focusTopic: _focusTopic ?? '', depth: _depth);
  CoachPageState stateOf(int page) => store.page(keyOf(page));
  CoachLesson? lessonOf(int page) => stateOf(page).lesson;

  /// Whether the lesson of [page] is being made.
  bool making(int page) => _making.containsKey(page);
  (CoachGap, String) gapOf(int page) => _gaps[page] ?? (CoachGap.none, '');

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
    for (final p in _allPages) {
      final text = textOf(p);
      var visuals = false;
      if (source.hasVisuals != null && text.trim().length < 200) {
        try {
          visuals = await source.hasVisuals!(p);
        } catch (_) {}
      }
      if (_disposed) return;
      _classifications[p] = classifySlide(text, page: p, totalPages: texts.length, hasVisuals: visuals);
    }

    _rebuildActivePages();
    final want = at ?? store.place;
    final explicitAt = at != null;
    var i = want == null ? -1 : _pages.indexOf(want);
    if (i < 0) i = 0;
    _lastSkipped = const [];
    if (_autoSkip && !explicitAt && _pages.isNotEmpty) {
      final skipped = <int>[];
      var j = i;
      while (j < _pages.length && !classificationOf(_pages[j]).important) {
        skipped.add(_pages[j]);
        j++;
      }
      if (j < _pages.length) {
        i = j;
        _lastSkipped = skipped;
      }
    }
    _at = i;
    _loaded = true;
    _arrive();
  }

  void _rebuildActivePages() {
    if (_texts.isEmpty) {
      _pages = const [];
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
          return;
        }
      }
    }
    _pages = scoped;
  }

  int? _nextIndex(int from) {
    for (var i = from + 1; i < _pages.length; i++) {
      if (!_autoSkip || classificationOf(_pages[i]).important) return i;
    }
    return null;
  }

  int? _prevIndex(int from) {
    for (var i = from - 1; i >= 0; i--) {
      if (!_autoSkip || classificationOf(_pages[i]).important) return i;
    }
    return null;
  }

  void next() {
    if (_finished || _pages.isEmpty) return;
    final target = _nextIndex(_at);
    if (target == null) {
      _finished = true;
      _lastSkipped = [for (var i = _at + 1; i < _pages.length; i++) _pages[i]];
      // (a walk that was finished starts over)
      unawaited(store.setPlace(_pages.first));
      _stop(const {});
      notifyListeners();
      return;
    }
    _lastSkipped = [for (var i = _at + 1; i < target; i++) _pages[i]];
    _at = target;
    _arrive();
  }

  void back() {
    if (_finished) {
      _finished = false;
      _lastSkipped = const [];
      if (_autoSkip && _pages.isNotEmpty && !classificationOf(_pages[_at]).important) {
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
        _lastSkipped = [for (var i = target + 1; i < _at; i++) _pages[i]];
        _at = target;
      }
    }
    _arrive();
  }

  /// Goes directly to [page] of the note (even if classified non-important).
  void goTo(int page) {
    var i = _pages.indexOf(page);
    if (i < 0 && _allPages.contains(page)) {
      _activeRange = range;
      _focusOnlyMatching = false;
      _rebuildActivePages();
      i = _pages.indexOf(page);
    }
    if (i < 0) return;
    _at = i;
    _finished = false;
    _lastSkipped = const [];
    _arrive();
  }

  /// Turns auto-skip of non-important slides on or off.
  void setAutoSkip(bool enabled) {
    if (_autoSkip == enabled) return;
    _autoSkip = enabled;
    _lastSkipped = const [];
    if (_loaded && !_finished && _autoSkip && _pages.isNotEmpty && !classificationOf(_pages[_at]).important) {
      final target = _nextIndex(_at);
      if (target != null) {
        _lastSkipped = [for (var i = _at; i < target; i++) _pages[i]];
        _at = target;
        _arrive();
        return;
      }
    }
    if (_loaded && !_finished) {
      _arrive();
      return;
    }
    notifyListeners();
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
    final currentPage = page;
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
    var i = currentPage == null ? -1 : _pages.indexOf(currentPage);
    if (i < 0) i = 0;
    if (_autoSkip && _pages.isNotEmpty && !classificationOf(_pages[i]).important) {
      final target = _nextIndex(i);
      if (target != null) {
        _lastSkipped = [for (var k = i; k < target; k++) _pages[k]];
        i = target;
      }
    }
    _at = i;
    _arrive();
  }

  void _arrive() {
    final page = this.page;
    if (page != null) {
      final state = stateOf(page);
      if (!state.visited) {
        state.visited = true;
        unawaited(store.save(keyOf(page)));
      }
      unawaited(store.setPlace(page));
      final nextIdx = _nextIndex(_at);
      final ahead = nextIdx == null ? null : _pages[nextIdx];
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
      final text = textOf(page);
      final thin = isThinPage(text);
      final model = source.model();
      if (model == null) {
        _gaps[page] = (thin ? CoachGap.thin : CoachGap.noModel, '');
        return;
      }
      // (a picture is only worth its cost where the words say little)
      final images = text.length < 400 ? await source.images(page) : const <AiImage>[];
      if (cancel.cancelled || _disposed) return;
      if (thin && images.isEmpty) {
        _gaps[page] = (CoachGap.thin, '');
        return;
      }
      final prevIdx = _prevIndex(_pages.indexOf(page));
      final prompt = lessonPrompt(
        pageText: text,
        page: page,
        outline: outlineOf(_texts),
        previous: prevIdx == null ? '' : lessonOf(_pages[prevIdx])?.remember ?? '',
        focusTopic: _focusTopic ?? '',
        depth: _depth,
      ).withImages(images);
      final reply = await model(prompt, cancel: cancel);
      if (cancel.cancelled || _disposed) return;
      final lesson = parseLesson(reply);
      if (lesson == null) {
        _gaps[page] = (CoachGap.failed, '');
        return;
      }
      stateOf(page).lesson = lesson;
      await store.save(keyOf(page));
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
      final reply = await model(retellPrompt(how, pageText: textOf(page), explanation: lesson.explanation, focusTopic: _focusTopic ?? ''));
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

  /// The pages gone through that have something to say in the recap.
  List<int> get taught => [for (final p in _pages) if (stateOf(p).visited && (lessonOf(p) != null || stateOf(p).questions.isNotEmpty)) p];

  /// Pages whose check was answered wrongly.
  List<int> get missedPages => [for (final p in _pages) if (stateOf(p).missed) p];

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
