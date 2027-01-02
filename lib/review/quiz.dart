import 'dart:math' as math;

import '../core/cloze.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/page_move_repository.dart';
import '../data/picture_refs.dart';
import '../core/page_moves.dart';

/// The kinds of questions of a saved quiz.
enum QuizType {
  choice('choice'),
  trueFalse('truefalse'),
  cloze('cloze'),
  free('free');

  /// The name it is kept under.
  final String wire;
  const QuizType(this.wire);

  static QuizType? of(Object? wire) => values.where((t) => t.wire == wire).firstOrNull;
}

String _text(Object? v) => v is String ? v : '';

/// A saved quiz (the header row of its group `q:<id>`).
class Quiz {
  static const hand = 'hand', fromNote = 'note', generated = 'generated', imported = 'import', plan = 'plan', graph = 'graph';

  final String id;
  final String name;

  /// The folder of the course it belongs to; null: none named (it then counts for the courses of the notes of its questions).
  final String? courseId;

  /// Where it came from: [hand], [fromNote], [generated], [imported], a study [plan] or a knowledge [graph].
  final String origin;

  /// What it was made for (a step of a study session), so that opening that again finds it; null: nothing of the kind.
  final String? key;

  /// Whether a question got wrong becomes a flashcard (only for questions that name a note).
  final bool wrongToCards;

  const Quiz({required this.id, required this.name, this.courseId, this.origin = hand, this.key, this.wrongToCards = true});

  Map<String, Object?> toData() => {'name': name, 'course': ?courseId, 'origin': origin, 'key': ?key, 'wrongToCards': wrongToCards};

  static Quiz fromItem(LearningItem i) {
    final d = i.data;
    return Quiz(
      id: i.id,
      name: _text(d['name']),
      courseId: d['course'] is String ? d['course'] as String : null,
      origin: d['origin'] is String ? d['origin'] as String : hand,
      key: d['key'] is String ? d['key'] as String : null,
      wrongToCards: d['wrongToCards'] != false,
    );
  }
}

/// One question. [prompt], [options] and [explanation] are Markdown with `$LaTeX$`.
class QuizItem {
  final String id;

  /// Null: a kind of question of a newer version, which is kept but not asked.
  final QuizType? type;

  /// The question; for [QuizType.cloze] the text with its `{{c1::...}}` parts.
  final String prompt;

  /// The choices of a [QuizType.choice] question.
  final List<String> options;

  /// Which choices are right (indices into [options]); for [QuizType.trueFalse] `[0]` means true and `[1]` false.
  final List<int> correct;

  /// The expected answer of a [QuizType.free] question.
  final String answer;
  final String explanation;

  /// The note (and page, zero-based) the question is about; evidence of what is known is kept there.
  final String? noteId;
  final int? page;

  /// Where on that page, or in that note, it rests (see `CitedPlace.anchor`): for a question made from speech, the moment of the recording.
  final String anchor;

  /// Where it stands among the questions of its quiz (smaller first).
  final double order;

  const QuizItem({this.id = '', required this.type, required this.prompt, this.options = const [], this.correct = const [], this.answer = '', this.explanation = '', this.noteId, this.page, this.anchor = '', this.order = 0});

  bool get isTrue => correct.firstOrNull == 0;

  /// The content keys of a question (a null value takes a key away).
  Map<String, Object?> toData() => {
        'type': type?.wire,
        'prompt': prompt,
        'options': type == QuizType.choice ? options : null,
        'correct': type == QuizType.choice || type == QuizType.trueFalse ? correct : null,
        'answer': type == QuizType.free ? answer : null,
        'explanation': explanation.isEmpty ? null : explanation,
        'noteId': noteId,
        'page': noteId == null ? null : page,
        // (only when there is one: a question changed by hand keeps what it had)
        if (anchor.isNotEmpty) 'anchor': anchor,
        'order': order,
      };

  static QuizItem fromItem(LearningItem i) {
    final d = i.data;
    final options = d['options'], correct = d['correct'], page = d['page'], order = d['order'];
    return QuizItem(
      id: i.id,
      type: QuizType.of(d['type']),
      prompt: _text(d['prompt']),
      options: [if (options is List) for (final o in options) _text(o)],
      correct: [if (correct is List) for (final c in correct) if (c is num) c.toInt()],
      answer: _text(d['answer']),
      explanation: _text(d['explanation']),
      noteId: d['noteId'] is String ? d['noteId'] as String : null,
      page: page is num ? page.toInt() : null,
      anchor: d['anchor'] is String ? d['anchor'] as String : '',
      order: order is num ? order.toDouble() : 0,
    );
  }

  QuizItem copyWith({String? id, double? order}) =>
      QuizItem(id: id ?? this.id, type: type, prompt: prompt, options: options, correct: correct, answer: answer, explanation: explanation, noteId: noteId, page: page, anchor: anchor, order: order ?? this.order);

  /// This question on page [page].
  QuizItem onPage(int? page) => page == this.page
      ? this
      : QuizItem(id: id, type: type, prompt: prompt, options: options, correct: correct, answer: answer, explanation: explanation, noteId: noteId, page: page, anchor: anchor, order: order);
}

/// How one question went in an attempt.
class QuizAnswer {
  final String questionId;
  final bool correct;

  /// 0 (not at all) to 10 (fully).
  final int score;

  /// What was typed (or chosen, or read of the writing, as text).
  final String answer;

  /// For an answer written by hand: the picture of the writing (see `CardRepository.putPicture`). Older versions do not read it.
  final String? picture;

  const QuizAnswer({required this.questionId, required this.correct, int? score, this.answer = '', this.picture}) : score = score ?? (correct ? 10 : 0);

  Map<String, Object?> toData() => {'q': questionId, 'correct': correct, 'score': score, if (answer.isNotEmpty) 'answer': answer, 'pic': ?picture};
}

/// One time a quiz was taken to its end. Never changed.
class QuizAttempt {
  final String id;
  final DateTime at;
  final List<QuizAnswer> answers;

  const QuizAttempt({this.id = '', required this.at, required this.answers});

  int get total => answers.length;
  int get right => answers.where((a) => a.correct).length;
  Set<String> get wrongIds => {for (final a in answers) if (!a.correct) a.questionId};

  static QuizAttempt fromItem(LearningItem i) {
    final at = i.data['at'], answers = i.data['answers'];
    return QuizAttempt(
      id: i.id,
      at: DateTime.fromMillisecondsSinceEpoch(at is num ? at.toInt() : i.updatedAt),
      answers: [
        if (answers is List)
          for (final a in answers)
            if (a is Map && a['q'] is String)
              QuizAnswer(
                  questionId: a['q'] as String, correct: a['correct'] == true, score: a['score'] is num ? (a['score'] as num).toInt() : null, answer: _text(a['answer']), picture: a['pic'] is String ? a['pic'] as String : null),
      ],
    );
  }
}

/// A quiz with its questions (in order) and attempts (the latest first).
class SavedQuiz {
  final Quiz quiz;
  final List<QuizItem> questions;
  final List<QuizAttempt> attempts;

  const SavedQuiz(this.quiz, this.questions, this.attempts);
}

/// The saved quizzes, over [LearningRepository]: the group `q:<quizId>` holds the `quiz` row (its id is the quiz's), a `question` row each
/// and an `attempt` row for each time it was taken. Edits keep the keys this version does not know.
class QuizRepository {
  final LearningRepository store;

  QuizRepository(this.store);

  /// Fires after a quiz changed, here or by a sync.
  Stream<void> get changes => store.changes.where((g) => g.any((x) => x.startsWith('q:')));

  late final PageMoveStore _moves = PageMoveStore(store.database);

  /// The question of the row [r], on the page its page is now.
  static QuizItem _read(LearningItem r, Map<String, PageMoves> moves) {
    final q = QuizItem.fromItem(r);
    final of = moves[q.noteId];
    return of == null ? q : q.onPage(of.current(q.page, LearningRepository.pagesSince(r.data, r.updatedAt)));
  }

  /// Every quiz that is there, by name.
  Future<List<SavedQuiz>> all() async {
    final out = <SavedQuiz>[];
    for (final g in await store.groups(prefix: 'q:')) {
      final q = await load(g.substring(2));
      if (q != null) out.add(q);
    }
    return out..sort((a, b) => a.quiz.name.toLowerCase().compareTo(b.quiz.name.toLowerCase()));
  }

  /// Null: there is no such quiz (questions that arrived for a removed one are not a quiz).
  Future<SavedQuiz?> load(String quizId) async {
    final rows = await store.list(LearningRepository.quizGroup(quizId));
    final header = rows.where((r) => r.kind == 'quiz' && r.id == quizId).firstOrNull;
    if (header == null) return null;
    final moves = await _moves.all();
    final questions = [for (final r in rows) if (r.kind == 'question') _read(r, moves)]
      ..sort((a, b) {
        final c = a.order.compareTo(b.order);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    final attempts = [for (final r in rows) if (r.kind == 'attempt') QuizAttempt.fromItem(r)]..sort((a, b) => b.at.compareTo(a.at));
    return SavedQuiz(Quiz.fromItem(header), questions, attempts);
  }

  /// The quiz made for [key] (see [Quiz.key]), the one taken last when there are several; null: none.
  Future<String?> findByKey(String key) async {
    final found = [for (final q in await all()) if (q.quiz.key == key && q.questions.isNotEmpty) q];
    if (found.isEmpty) return null;
    int taken(SavedQuiz q) => q.attempts.firstOrNull?.at.millisecondsSinceEpoch ?? 0;
    found.sort((a, b) {
      final c = taken(b).compareTo(taken(a));
      return c != 0 ? c : a.quiz.id.compareTo(b.quiz.id);
    });
    return found.first.quiz.id;
  }

  /// Makes a quiz with [questions] in the order given; the answer is its id.
  Future<String> create({required String name, String? courseId, String origin = Quiz.hand, String? key, bool wrongToCards = true, List<QuizItem> questions = const []}) async {
    final id = LearningRepository.newId();
    final grp = LearningRepository.quizGroup(id);
    await store.insertAll(grp, [
      (id: id, kind: 'quiz', data: Quiz(id: id, name: name, courseId: courseId, origin: origin, key: key, wrongToCards: wrongToCards).toData()),
      for (final (i, q) in questions.indexed) (id: LearningRepository.newId(), kind: 'question', data: _clean(q.copyWith(order: i + 1.0).toData())),
    ]);
    return id;
  }

  /// Writes a quiz whose ids and version come from content other devices have too: only what is not there yet (also not removed) is written,
  /// so edits and removals stay. [questions] need ids of their own; their order is the order given.
  Future<void> importIfAbsent(Quiz quiz, List<QuizItem> questions, {required int hlc}) async {
    final grp = LearningRepository.quizGroup(quiz.id);
    await store.insertAll(grp, [
      (id: quiz.id, kind: 'quiz', data: quiz.toData()),
      for (final (i, q) in questions.indexed) (id: q.id, kind: 'question', data: _clean(q.copyWith(order: i + 1.0).toData())),
    ], hlc: hlc);
  }

  static Map<String, Object?> _clean(Map<String, Object?> data) => data..removeWhere((_, v) => v == null);

  Future<void> rename(String quizId, String name) => store.update(quizId, {'name': name});
  Future<void> setCourse(String quizId, String? courseId) => store.update(quizId, {'course': courseId});
  Future<void> setWrongToCards(String quizId, bool on) => store.update(quizId, {'wrongToCards': on});
  Future<void> delete(String quizId) async {
    final grp = LearningRepository.quizGroup(quizId);
    final pictured = (await store.list(grp, kind: 'attempt')).any((a) => answerPictures(a.data).isNotEmpty);
    await store.removeGroup(grp);
    // (the pictures of the written answers of its attempts; without any there is nothing to look through)
    if (pictured) await CardRepository.prunePicturesIn(store.database);
  }

  /// Adds [q] as the last question. Throws [ArgumentError] when it is too large to keep.
  Future<QuizItem> addQuestion(String quizId, QuizItem q) async {
    final last = (await load(quizId))?.questions.lastOrNull?.order ?? 0;
    final data = _clean(q.copyWith(order: last.floorToDouble() + 1).toData());
    // (where pages of the note were moved before, the question says it was written after that)
    if (data['page'] != null && !(await _moves.of(q.noteId!)).isEmpty) {
      data['pt'] = await PageMoveStore.stampIn(store.database, q.noteId!, DateTime.now().millisecondsSinceEpoch);
    }
    return _read(await store.put(LearningRepository.quizGroup(quizId), 'question', data), await _moves.all());
  }

  /// Writes the content of an existing question (its place stays; [move] changes that).
  Future<void> updateQuestion(QuizItem q) async {
    final data = q.toData()..remove('order');
    final old = q.noteId == null ? null : await store.get(q.id);
    final moves = old == null ? PageMoves.empty : await _moves.of(q.noteId!);
    if (old != null && !moves.isEmpty) {
      final since = LearningRepository.pagesSince(old.data, old.updatedAt);
      final was = QuizItem.fromItem(old);
      if (was.noteId == q.noteId && moves.current(was.page, since) == q.page) {
        // (the page was not changed by hand: what the row says of it stays, also while that page is gone)
        data
          ..remove('page')
          ..['pt'] = since;
      } else {
        data['pt'] = await PageMoveStore.stampIn(store.database, q.noteId!, DateTime.now().millisecondsSinceEpoch);
      }
    }
    await store.update(q.id, data);
  }

  Future<void> removeQuestion(String questionId) => store.remove(questionId);

  /// A copy of the question right after it, with the keys this version does not know.
  Future<void> duplicateQuestion(String quizId, String questionId) async {
    final questions = (await load(quizId))?.questions ?? const <QuizItem>[];
    final at = questions.indexWhere((q) => q.id == questionId);
    final row = at < 0 ? null : await store.get(questionId);
    if (row == null) return;
    // (the copy means the same pages as of the same time)
    final copy = await store.put(row.grp, 'question', {...row.data, if (row.data['page'] != null) 'pt': LearningRepository.pagesSince(row.data, row.updatedAt)});
    final order = [for (final q in questions) q.id]..insert(at + 1, copy.id);
    await _arrange(order, {for (final q in questions) q.id: q.order, copy.id: questions[at].order}, copy.id);
  }

  /// Moves the question at [from] to the place [to] (indices of the list as shown; [to] counts with the question taken out).
  Future<void> move(String quizId, int from, int to) async {
    final questions = (await load(quizId))?.questions ?? const <QuizItem>[];
    if (from < 0 || from >= questions.length || to < 0 || to >= questions.length || from == to) return;
    final order = [for (final q in questions) q.id];
    final id = order.removeAt(from);
    order.insert(to, id);
    await _arrange(order, {for (final q in questions) q.id: q.order}, id);
  }

  /// Gives [id] an order key between its neighbours in [order], so that only its row changes; when there is no room, all are numbered anew.
  Future<void> _arrange(List<String> order, Map<String, double> keys, String id) async {
    final at = order.indexOf(id);
    final before = at > 0 ? keys[order[at - 1]]! : null;
    final after = at + 1 < order.length ? keys[order[at + 1]]! : null;
    final key = before == null ? (after ?? 2) - 1 : (after == null ? before + 1 : (before + after) / 2);
    if ((before == null || key > before) && (after == null || key < after)) {
      await store.update(id, {'order': key});
      return;
    }
    for (final (i, x) in order.indexed) {
      await store.update(x, {'order': i + 1});
    }
  }

  /// Keeps an attempt. Typed answers are cut, and left out when the row would still be too large.
  Future<void> addAttempt(String quizId, QuizAttempt attempt) async {
    Map<String, Object?> data(int length) => {
          'at': attempt.at.millisecondsSinceEpoch,
          'answers': [
            for (final a in attempt.answers) QuizAnswer(questionId: a.questionId, correct: a.correct, score: a.score, answer: a.answer.substring(0, math.min(a.answer.length, length)), picture: a.picture).toData(),
          ],
        };
    var kept = data(500);
    if (LearningRepository.encodeData(kept) == null) kept = data(0);
    await store.put(LearningRepository.quizGroup(quizId), 'attempt', kept);
  }
}

// ---- marking and showing -------------------------------------------------------------

/// What is compared of a typed answer: case, spaces, `$` around formulas and punctuation at the end do not count.
String normalizeAnswer(String s) => s.toLowerCase().replaceAll(r'$', '').replaceAll(RegExp(r'\s+'), ' ').trim().replaceAll(RegExp(r'[.,;:!?]+$'), '').trim();

/// The hidden parts of a cloze question, in the order they stand in the text.
List<String> clozeBlanks(String text) => [for (final m in clozePattern.allMatches(text)) m[2]!];

/// A cloze text with its parts hidden (`[...]` or the hint), numbered when there are several, in bold.
String clozeQuestion(String text) {
  final many = clozePattern.allMatches(text).length > 1;
  var i = 0;
  return text.replaceAllMapped(clozePattern, (m) {
    i++;
    final hint = (m[3] ?? '').isEmpty ? '...' : m[3]!;
    return '**[${many ? '$i: ' : ''}$hint]**';
  });
}

/// A cloze text with the hidden parts shown, in bold.
String clozeSolution(String text) => text.replaceAllMapped(clozePattern, (m) => '**${m[2]}**');

/// Whether every typed answer matches its hidden part.
bool clozeRight(String text, List<String> typed) {
  final blanks = clozeBlanks(text);
  return blanks.length == typed.length && Iterable<int>.generate(blanks.length).every((i) => normalizeAnswer(blanks[i]) == normalizeAnswer(typed[i]));
}

/// Whether exactly the right choices are the chosen ones.
bool choiceRight(QuizItem q, Set<int> chosen) => chosen.length == q.correct.toSet().length && chosen.containsAll(q.correct);

/// Whether a question can be asked: of a known kind and with what its kind needs.
bool askable(QuizItem q) =>
    q.prompt.trim().isNotEmpty &&
    switch (q.type) {
      QuizType.choice => q.options.length >= 2 && q.correct.isNotEmpty && q.correct.every((c) => c >= 0 && c < q.options.length),
      QuizType.trueFalse => q.correct.length == 1 && (q.correct.single == 0 || q.correct.single == 1),
      QuizType.cloze => hasCloze(q.prompt),
      QuizType.free => q.answer.trim().isNotEmpty,
      null => false,
    };
