/// The walk through a note: which page is in front, what the coach says about it (made when the page comes, the next one ahead), what
/// was asked and answered. It shows nothing; the panel listens to it.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../ai/ai_prompt.dart';
import '../ai/text_provider.dart';
import '../graph/study.dart';
import 'coach_lesson.dart';
import 'coach_state.dart';

typedef CoachModel = Future<String> Function(AiPrompt prompt, {AiCancel? cancel});

/// What the coach needs of the note and the AI.
class CoachSource {
  /// The text of each page, by page.
  final Future<List<String>> Function() pages;

  /// Null: there is no model to ask now.
  final CoachModel? Function() model;

  /// The pictures of a page for a model that can see them; empty: it cannot, or there are none.
  final Future<List<AiImage>> Function(int page) images;
  const CoachSource({required this.pages, required this.model, this.images = _noImages});

  static Future<List<AiImage>> _noImages(int page) async => const [];
}

/// Why a page has no lesson.
enum CoachGap { none, noModel, thin, failed }

class CoachController extends ChangeNotifier {
  final CoachSource source;
  final CoachStore store;

  /// The pages gone through (a session's part); null: all of the note.
  final (int, int)? range;

  CoachController(this.source, this.store, {this.range});

  List<String> _texts = const [];
  List<int> _pages = const [];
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

  String textOf(int page) => page >= 0 && page < _texts.length ? _texts[page] : '';
  String keyOf(int page) => coachPageKey(textOf(page), page);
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
    final (from, to) = range ?? (0, texts.length - 1);
    _pages = [for (var p = math.max(0, from); p <= math.min(texts.length - 1, to); p++) p];
    final want = at ?? store.place;
    final i = want == null ? -1 : _pages.indexOf(want);
    _at = i < 0 ? 0 : i;
    _loaded = true;
    _arrive();
  }

  void next() {
    if (_finished || _pages.isEmpty) return;
    if (_at >= _pages.length - 1) {
      _finished = true;
      // (a walk that was finished starts over)
      unawaited(store.setPlace(_pages.first));
      _stop(const {});
      notifyListeners();
      return;
    }
    _at++;
    _arrive();
  }

  void back() {
    if (_finished) {
      _finished = false;
    } else if (_at > 0) {
      _at--;
    } else {
      return;
    }
    _arrive();
  }

  /// Goes to [page] of the note, if it is one of the walk.
  void goTo(int page) {
    final i = _pages.indexOf(page);
    if (i < 0) return;
    _at = i;
    _finished = false;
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
      final ahead = _at + 1 < _pages.length ? _pages[_at + 1] : null;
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
      final before = _pages.indexOf(page) - 1;
      final prompt = lessonPrompt(
        pageText: text,
        page: page,
        outline: outlineOf(_texts),
        previous: before < 0 ? '' : lessonOf(_pages[before])?.remember ?? '',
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
      if (!cancel.cancelled) _gaps[page] = (CoachGap.failed, '$e');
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

  /// Says the page in front again, [how] asked.
  Future<void> retell(CoachRetelling how) async {
    final page = this.page, model = source.model();
    if (page == null || model == null || _retelling) return;
    final lesson = lessonOf(page);
    if (lesson == null) return;
    _retelling = true;
    notifyListeners();
    try {
      final reply = await model(retellPrompt(how, pageText: textOf(page), explanation: lesson.explanation));
      final said = reply.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
      if (!_disposed && said.isNotEmpty) {
        final more = stateOf(page).more..add(said);
        if (more.length > 4) more.removeAt(0);
        await store.save(keyOf(page));
      }
    } catch (e) {
      debugPrint('the coach could not say it again: $e');
    } finally {
      _retelling = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> answerCheck(int page, int option) async {
    stateOf(page).picked = option;
    notifyListeners();
    await store.save(keyOf(page));
  }

  Future<void> addQuestion(int page, String question, [String answer = '']) async {
    stateOf(page).questions.add(CoachQuestion(question, answer));
    if (!_disposed) notifyListeners();
    await store.save(keyOf(page));
  }

  /// The pages gone through that have something to say in the recap.
  List<int> get taught => [for (final p in _pages) if (stateOf(p).visited && (lessonOf(p) != null || stateOf(p).questions.isNotEmpty)) p];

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
