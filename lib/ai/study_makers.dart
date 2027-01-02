/// What makes study material of notes without a screen: the assistant's tools and the jobs call it, both through [StudyMakers]. A call
/// only names what to make and from which notes; what is done is fixed here. Nothing here edits the text of a note, deletes what it did
/// not make, or writes to a calendar.
///
/// Quizzes, exams and cards are kept unencrypted: nothing of a locked note gets into them, nor into a request, also when the note is
/// locked while the model writes. Which notes may be read is looked at afresh right before reading and right before keeping.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateUtils;

import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../graph/study.dart';
import '../l10n/language.dart';
import '../review/mastery_repository.dart';
import '../review/mock_exam.dart';
import '../review/note_cards.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart';
import '../review/study_generate.dart';
import '../review/study_planner.dart';
import 'package:notation_content/search/search_query.dart' show SearchPlace;
import 'ai_prompt.dart';
import 'ai_service.dart';
import 'citations.dart' show handwritingMark;
import 'flashcards.dart';
import 'note_ai.dart';
import 'student_context.dart';
import 'text_provider.dart';

/// The makers there are. A job or a call can only choose among these.
enum MakerKind { quiz, exam, cards, summary, guide, weak, sessions }

/// One thing to make: what, from which notes, and the few choices there are.
@immutable
class MakerCall {
  /// The most notes that are written from without being named.
  static const maxAtOnce = 30;

  /// The most notes one call may name, the most questions or cards, the longest time, the longest title.
  static const maxNotes = 500, maxCount = 30, maxMinutes = 600, maxTitle = 100;

  final MakerKind kind;
  final Set<String> noteIds;
  final int? count;
  final int? minutes;
  final String? title;

  /// A day without a time (an exam).
  final DateTime? day;

  const MakerCall({required this.kind, this.noteIds = const {}, this.count, this.minutes, this.title, this.day});

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'notes': noteIds.toList(),
        'count': ?count,
        'minutes': ?minutes,
        'title': ?title,
        if (day != null) 'day': dayText(day!),
      };

  /// Null for an unknown kind or a value out of bounds.
  static MakerCall? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = MakerKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final notes = j['notes'] ?? const [];
    final count = j['count'], minutes = j['minutes'], title = j['title'], day = j['day'];
    if (kind == null || notes is! List || notes.length > maxNotes || notes.any((n) => n is! String || n.isEmpty || n.length > 200)) return null;
    if (count != null && (count is! int || count < 1 || count > maxCount)) return null;
    if (minutes != null && (minutes is! int || minutes < 1 || minutes > maxMinutes)) return null;
    if (title != null && (title is! String || title.length > maxTitle)) return null;
    final when = day == null ? null : parseDay(day);
    if (day != null && when == null) return null;
    return MakerCall(kind: kind, noteIds: {...notes.cast<String>()}, count: count as int?, minutes: minutes as int?, title: title as String?, day: when);
  }

  static String dayText(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The day [text] says (like 2026-12-24); null when it is none.
  static DateTime? parseDay(Object? text) {
    if (text is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return null;
    final d = DateTime.parse(text);
    return dayText(d) == text ? d : null;
  }
}

enum MadeKind { quiz, exam, cards, text, weak, sessions }

/// What came of a call: enough to open it, to undo it, and to tell the model ([text]).
///
/// [id] is the quiz, the exam, the plan the sessions are for (null: a new one, not kept), the note a summary or guide of one note is of,
/// or the made item of several notes. [madeIds] is what this call wrote and [StudyMakers.undo] may take away (empty: nothing).
@immutable
class Made {
  static const maxIds = 1000;

  final MadeKind kind;
  final String? id;
  final String title;
  final int count;
  final Set<String> noteIds;
  final List<String> madeIds;
  final String text;

  const Made({required this.kind, this.id, this.title = '', this.count = 0, this.noteIds = const {}, this.madeIds = const [], this.text = ''});

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'id': ?id,
        'title': title,
        'count': count,
        'notes': noteIds.toList(),
        if (madeIds.isNotEmpty) 'made': madeIds,
        'text': text,
      };

  static Made? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = MadeKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final notes = j['notes'] ?? const [], made = j['made'] ?? const [];
    if (kind == null || notes is! List || made is! List || notes.length > MakerCall.maxNotes || made.length > maxIds) return null;
    if (j['title'] is! String || j['count'] is! int) return null;
    return Made(
      kind: kind,
      id: j['id'] is String ? j['id'] as String : null,
      title: j['title'] as String,
      count: j['count'] as int,
      noteIds: {for (final n in notes) if (n is String) n},
      madeIds: [for (final m in made) if (m is String) m],
      text: j['text'] is String ? j['text'] as String : '',
    );
  }
}

/// What makes study material; see [AppStudyMakers].
abstract class StudyMakers {
  /// Makes [call]. Fails with a [StateError] whose text is for the person; nothing is kept when it fails or is cancelled.
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress});

  /// Removes what [made] wrote. False when some of it was used since and so stays.
  Future<bool> undo(Made made);

  /// Those of [noteIds] that exist and are neither locked nor being locked, as it is now.
  Future<Set<String>> readable(Set<String> noteIds);
}

/// The real [StudyMakers], over the services of the app: it needs no editor and no screen, so it goes on after a note was left.
class AppStudyMakers implements StudyMakers {
  final NoteRepository notes;
  final AiService ai;
  final CardRepository cards;
  final QuizRepository quizzes;
  final MockExamRepository exams;
  final MasteryRepository? log;

  /// Null: no study sessions here.
  final StudyPlanner? planner;

  /// Whether the AI features are on.
  final bool Function() enabled;
  final DateTime Function() _now;

  AppStudyMakers({
    required this.notes,
    required this.ai,
    required this.cards,
    QuizRepository? quizzes,
    MockExamRepository? exams,
    this.log,
    this.planner,
    bool Function()? enabled,
    DateTime Function()? now,
  })  : quizzes = quizzes ?? QuizRepository(LearningRepository(notes.database)),
        exams = exams ?? MockExamRepository(notes.settings),
        enabled = enabled ?? (() => true),
        _now = now ?? DateTime.now;

  /// The most notes questions, cards or a text are written from at once, and the fewest characters worth making cards from.
  static const _maxWritten = MakerCall.maxAtOnce, _cardText = 80;

  /// The requests under way, so that [close] can stop them.
  final _live = <AiCancel>{};
  bool _closed = false;

  /// Stops what is under way and takes no more; called before the services close.
  void close() {
    _closed = true;
    for (final c in _live) {
      c.cancel();
    }
  }

  @override
  Future<Set<String>> readable(Set<String> noteIds) async => {...(await _titles(noteIds)).keys};

  /// The titles, on one line each, of the notes of [noteIds] that may be read now (null: of all notes), in the order of [noteIds].
  Future<Map<String, String>> _titles(Set<String>? noteIds) async {
    final all = {for (final n in await notes.listNotes()) if (!n.locked) n.id: n};
    final shut = await notes.locks.hidden.closedNow();
    return {
      for (final id in noteIds ?? all.keys)
        if (all[id] case final n? when !shut.contains(id)) id: StudentContextSource.oneLine(n.title).isEmpty ? tr('Untitled') : StudentContextSource.oneLine(n.title),
    };
  }

  Future<Map<String, String>> _open(Set<String> noteIds) async {
    final open = await _titles(noteIds);
    if (open.isEmpty) throw StateError(tr('None of these notes can be read: they are locked or gone.'));
    return open;
  }

  void _stopped(AiCancel cancel) {
    if (cancel.cancelled) throw StateError(tr('(stopped)'));
  }

  TextModelProvider _provider() {
    final p = ai.provider;
    if (p == null || !enabled() || p.state != ProviderState.ready) throw StateError(tr('No AI provider is set up.'));
    return p;
  }

  Future<String> _complete(AiPrompt prompt, {int maxTokens = 900, AiCancel? cancel}) => AiService.completeWhole(_provider(), prompt, maxTokens: maxTokens, cancel: cancel);

  @override
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress}) async {
    final stop = AiCancel(cancel);
    if (_closed) stop.cancel();
    _live.add(stop);
    try {
      _stopped(stop);
      final say = onProgress ?? (_) {};
      return switch (call.kind) {
        MakerKind.quiz => await _quiz(call, stop, say),
        MakerKind.exam => await _exam(call, stop, say),
        MakerKind.cards => await _cards(call, stop, say),
        MakerKind.summary => await _text(call, NoteAiKind.summary, stop, say),
        MakerKind.guide => await _text(call, NoteAiKind.studyGuide, stop, say),
        MakerKind.weak => await _weak(call, stop),
        MakerKind.sessions => await _sessions(call, stop),
      };
    } catch (_) {
      _stopped(stop);
      rethrow;
    } finally {
      _live.remove(stop);
    }
  }

  /// Runs [work], which sends the text of the notes [ids], with a cancel of its own that putting one of them away sets: nothing more of
  /// it is sent then. Null: one of them may not be read any more (nothing of what came of it is to be kept). A check that fails counts
  /// as a note that was put away: the request is stopped and nothing is kept.
  Future<T?> _watched<T>(Set<String> ids, AiCancel cancel, Future<T> Function(AiCancel stop) work) async {
    final stop = AiCancel(cancel);
    var shut = false;
    final checks = <Future<void>>[];
    Future<bool> open() async => (await readable(ids)).length == ids.length;
    Future<void> check() async {
      var still = false;
      try {
        still = await open();
      } catch (e) {
        debugPrint('looking at the locks failed: $e');
      }
      if (still) return;
      shut = true;
      stop.cancel();
    }

    final watch = notes.locks.hidden.changes.listen((_) => checks.add(check()));
    try {
      if (!await open()) return null;
      final T result;
      try {
        result = await work(stop);
      } on StateError {
        await Future.wait(checks);
        if (shut || !await open()) return null;
        rethrow;
      }
      // (a request that was stopped may have answered with a part: none of it is kept)
      await Future.wait(checks);
      return !shut && await open() ? result : null;
    } finally {
      unawaited(watch.cancel());
    }
  }

  StateError _lockedMeanwhile() => StateError(tr('A note was locked while this was written, so nothing was kept.'));

  static String _quoted(String s) => '"${StudentContextSource.oneLine(s)}"';

  /// How many of [count] things each of [n] notes is asked for, spread evenly.
  static List<int> _shares(int count, int n) => [for (var i = 0; i < n; i++) count ~/ n + (i < count % n ? 1 : 0)];

  /// How many notes something was made from, for the model; [asked] were named.
  static String _from(int used, int asked) =>
      used < asked ? '$used of the $asked notes (the others were left out)' : '$used ${used == 1 ? 'note' : 'notes'}';

  // ---- quiz

  Future<Made> _quiz(MakerCall call, AiCancel cancel, void Function(String) say) async {
    final first = await _open(call.noteIds);
    _provider();
    say(tr('Reading the document...'));
    final facts = <String, List<StudyFact>>{};
    for (final id in first.keys) {
      final own = await noteFacts(notes, id);
      // (a title alone, which is on no page, is nothing to ask about)
      if (own.any((f) => f.page != null && f.sentence.trim().isNotEmpty)) facts[id] = own;
    }
    if (facts.isEmpty) throw StateError(tr('There is no text to make a quiz from.'));
    final count = call.count ?? 8;
    final used = facts.keys.take(count < _maxWritten ? count : _maxWritten).toList();
    final shares = _shares(count, used.length);
    final questions = <QuizItem>[];
    say(tr('Writing...'));
    for (final (i, id) in used.indexed) {
      _stopped(cancel);
      // (each note is asked about on its own: what came of one that is locked meanwhile can be left out)
      final made = await _watched({id}, cancel, (stop) => generateQuestions(_complete, facts[id]!, shares[i], const {QuizType.choice}, stop, budget: ai.writeChars, parallel: parallelOf(ai.provider)));
      if (made == null) continue;
      questions.addAll([
        for (final q in made) QuizItem(type: q.type, prompt: q.prompt, options: q.options, correct: q.correct, answer: q.answer, explanation: q.explanation, noteId: id, page: q.page),
      ]);
    }
    _stopped(cancel);
    final open = await _open({...used});
    questions.removeWhere((q) => !open.containsKey(q.noteId));
    if (questions.isEmpty) throw StateError(tr('The AI did not write any usable questions. Try again.'));
    final from = {for (final q in questions) q.noteId!};
    // (a title that was chosen while a note could be read may say something of one that is locked since)
    final name = (open.length == used.length ? call.title : null) ?? (from.length == 1 ? open[from.single]! : tr('Quiz'));
    final id = await quizzes.create(name: name, origin: Quiz.generated, questions: questions);
    return Made(
      kind: MadeKind.quiz,
      id: id,
      title: name,
      count: questions.length,
      // (a chosen title may speak of any note that was read for this)
      noteIds: name == call.title ? {...used} : from,
      madeIds: await _rowsOf(id),
      text: 'Done: a quiz ${_quoted(name)} with ${questions.length} questions was made from ${_from(from.length, call.noteIds.length)}.',
    );
  }

  /// The rows of a quiz with their versions, to tell whether it was used or changed since.
  Future<List<String>> _rowsOf(String quizId) async => [for (final r in await quizzes.store.list(LearningRepository.quizGroup(quizId), includeRemoved: true)) '${r.id}@${r.hlc}']..sort();

  // ---- practice exam

  /// All the text of note [id] by page, as the search and the quizzes read it: the written document, text boxes, the PDF, handwriting and
  /// the formulas in it. Empty when it may not be read.
  Future<Map<int, String>> _pageTexts(String id) async {
    final pages = <int, List<String>>{};
    if ((await readable({id})).isEmpty) return const {};
    for (final s in await notes.text.searchSources(noteId: id)) {
      if (s.place == SearchPlace.title || s.place == SearchPlace.pdfName || s.page < 0 || s.text.trim().isEmpty) continue;
      pages.putIfAbsent(s.page, () => []).add(s.place == SearchPlace.handwriting ? '$handwritingMark${s.text.trim()}' : s.text.trim());
    }
    for (final f in await notes.text.inkFormulas(id)) {
      pages.putIfAbsent(f.page, () => []).add('$handwritingMark\$${f.latex.trim()}\$');
    }
    return {for (final e in pages.entries) e.key: e.value.join('\n')};
  }

  Future<Made> _exam(MakerCall call, AiCancel cancel, void Function(String) say) async {
    final first = await _open(call.noteIds);
    _provider();
    // (a fresh one for each call: it keeps the texts it read)
    final maker = StudyMaterialMaker(
      pageTexts: _pageTexts,
      documentText: (_) async => '',
      model: () => ai.provider,
      enabled: enabled,
    );
    say(tr('The assistant is writing the questions...'));
    final texts = <String, int>{};
    for (final id in first.keys) {
      final text = await maker.passagesOfNote(id);
      if (text.isNotEmpty) texts[id] = text.length;
    }
    // (a question for each note as far as the questions go, those with the most text first; one note at a time: the text of one that is
    // locked meanwhile is not sent)
    final count = (call.count ?? (texts.length < 5 ? 5 : texts.length)).clamp(2, 20);
    final chosen = (texts.keys.toList()..sort((a, b) => texts[b]!.compareTo(texts[a]!))).take(count).toList();
    final shares = _shares(count, chosen.length);
    final written = <({String noteId, Flashcard card})>[];
    for (final (i, id) in chosen.indexed) {
      _stopped(cancel);
      written.addAll(await _watched({id}, cancel, (stop) => maker.makeExamQuestions([id], shares[i], cancel: stop)) ?? const []);
    }
    _stopped(cancel);
    final open = await _open(call.noteIds);
    final kept = [for (final w in written) if (open.containsKey(w.noteId)) w];
    if (kept.isEmpty) throw StateError(tr('The assistant did not write any questions. Try again.'));
    final ids = <String>[];
    final made = <String>{};
    final from = <String>{};
    try {
      for (final note in {for (final w in kept) w.noteId}) {
        if ((await readable({note})).isEmpty) continue;
        final added = await keepExamCards(cards, note, [for (final w in kept) if (w.noteId == note) w.card]);
        ids.addAll([for (final id in added.ids) if (!ids.contains(id)) id]);
        made.addAll(added.made);
        from.add(note);
      }
    } catch (_) {
      // (the locks could not be looked at: nothing of this stays)
      if (made.isNotEmpty) await cards.removeAll(made.toList());
      rethrow;
    }
    if (ids.isEmpty) throw StateError(tr('None of these notes can be read: they are locked or gone.'));
    final title = (open.length == first.length ? call.title : null) ?? (from.length == 1 ? tr('Practice exam: {name}', {'name': open[from.single]!}) : tr('Practice exam'));
    // (not started: the clock runs from when the person opens it)
    final exam = await saveMockExam(cards, exams, title: title, minutes: (call.minutes ?? ids.length * 2).clamp(1, 180), ids: ids, made: made, named: call.title != null);
    return Made(
      kind: MadeKind.exam,
      id: exam.id,
      title: title,
      count: ids.length,
      // (a chosen title may speak of any note that was read for this)
      noteIds: title == call.title ? {...chosen} : from,
      madeIds: made.toList(),
      text: 'Done: a practice exam ${_quoted(title)} with ${ids.length} questions, ${exam.minutes} minutes, was made from ${_from(from.length, call.noteIds.length)}. It starts when the person opens it.',
    );
  }

  // ---- cards

  Future<Made> _cards(MakerCall call, AiCancel cancel, void Function(String) say) async {
    final first = await _open(call.noteIds);
    _provider();
    say(tr('Reading the document...'));
    final texts = <String, String>{};
    for (final id in first.keys) {
      final text = await notes.text.noteText(id, limit: ai.readLimit);
      if (text.trim().length >= _cardText) texts[id] = text;
    }
    if (texts.isEmpty) throw StateError(tr('Too little text to make flashcards from'));
    final count = call.count ?? cardsFromNoteCount;
    final used = texts.keys.take(count < _maxWritten ? count : _maxWritten).toList();
    final shares = _shares(count, used.length);
    say(tr('Writing flashcards...'));
    final written = <String, List<Flashcard>>{};
    for (final (i, id) in used.indexed) {
      _stopped(cancel);
      final list = await _watched({id}, cancel, (stop) => cardsFromText(ai, texts[id]!, shares[i], stop));
      if (list != null) written[id] = list;
    }
    _stopped(cancel);
    final made = <String>[];
    final from = <String>{};
    var there = 0;
    final Map<String, String> open;
    final String? named;
    try {
      for (final MapEntry(key: id, value: list) in written.entries) {
        if (list.isEmpty || (await readable({id})).isEmpty) continue;
        final added = await keepNoteCards(cards, id, list, now: _now());
        made.addAll(added.made);
        there += added.ids.length;
        from.add(id);
      }
      if (there == 0) throw StateError(tr('The model did not make any flashcards. Try again.'));
      open = await _titles(from);
      // (a title that was chosen while a note could be read may say something of one that is locked since)
      named = (await readable({...used})).length == used.length ? call.title : null;
    } catch (_) {
      if (made.isNotEmpty) await cards.removeAll(made);
      rethrow;
    }
    final title = named ?? (from.length == 1 ? open[from.single] ?? '' : tr('Flashcards'));
    return Made(
      kind: MadeKind.cards,
      title: title,
      count: made.length,
      noteIds: named != null ? {...used} : from,
      madeIds: made,
      text: made.isEmpty
          ? 'The cards of this kind are kept already: no new ones (from ${_from(from.length, call.noteIds.length)}).'
          : 'Done: ${made.length} new flashcards from ${_from(from.length, call.noteIds.length)} were kept for review.',
    );
  }

  // ---- summary and study guide

  Future<Made> _text(MakerCall call, NoteAiKind kind, AiCancel cancel, void Function(String) say) async {
    final first = await _open(call.noteIds);
    final what = kind == NoteAiKind.summary ? 'summary' : 'study guide';
    final label = tr(kind.label);
    final noteAi = NoteAi(notes, ai);
    if (first.length > _maxWritten) throw StateError(tr('That is too many notes at once: name fewer of them.'));
    Future<void> stillOpen(Iterable<String> used) async {
      _stopped(cancel);
      if ((await readable({...used})).length != used.length) throw _lockedMeanwhile();
    }

    if (first.length == 1) {
      final id = first.keys.single;
      Made of(String text, [List<String> made = const []]) =>
          Made(kind: MadeKind.text, id: id, title: '$label: ${first[id]}', count: 1, noteIds: {id}, madeIds: made, text: text);
      // (one that is there is never written over, neither by hand nor by the model)
      final kept = await noteAi.saved(id, kind);
      if (kept != null) return of('There is already a $what of ${_quoted(first[id]!)}; it was kept as it is.');
      _provider();
      say(tr('Writing...'));
      final row = await _watched({id}, cancel, (stop) => noteAi.get(id, kind, cancel: stop, onProgress: say, beforeKeep: () => stillOpen([id]), keepOlder: true)) ?? (throw _lockedMeanwhile());
      // (written by the person while the model wrote)
      if (row.byHand) return of('There is already a $what of ${_quoted(first[id]!)}; it was kept as it is.');
      return of('Done: a $what of ${_quoted(first[id]!)} was made and kept with the note.', ['ai:${kind.id}@${row.createdAt.millisecondsSinceEpoch}']);
    }
    _provider();
    say(tr('Writing...'));
    final holder = first.keys.first;
    var used = const <String>[];
    // (their texts are read together: putting one away stops the whole request)
    final made = await _watched({...first.keys}, cancel, (stop) => noteAi.makeFromSources(kind, {...first.keys}, noteId: holder, cancel: stop, beforeKeep: (list) async {
              used = list;
              await stillOpen(list);
            })) ??
        (throw _lockedMeanwhile());
    final item = await quizzes.store.get(made);
    return Made(
      kind: MadeKind.text,
      id: made,
      title: '$label: ${tr('{n} notes', {'n': used.length})}',
      count: 1,
      // (the note it is kept with first)
      noteIds: {holder, ...used},
      madeIds: ['made:$made@${item?.hlc ?? 0}'],
      text: 'Done: a $what of ${used.length} notes was made and kept with ${_quoted(first[holder]!)}.',
    );
  }

  // ---- weak places

  // Read also when "Let the tutor use this" is off: that switch is about what is sent to a model, and here nothing is. A job keeps the
  // result on the device. The assistant's tool, whose answer goes to a model, asks the switch itself (see `makerTools`).
  Future<Made> _weak(MakerCall call, AiCancel cancel) async {
    final within = call.noteIds.isEmpty ? null : {...(await _open(call.noteIds)).keys};
    final source = StudentContextSource(notes: notes, log: log, asked: true, cards: cards, now: _now);
    final StudentContext found;
    try {
      found = await source.read(within: within);
    } finally {
      source.dispose();
    }
    _stopped(cancel);
    final lines = [
      for (final w in found.weak) '- ${_quoted(w.title)}${w.page == null ? '' : ', page ${w.page! + 1}'}: about ${(w.recall * 100).round()}% remembered (note id ${w.noteId})',
    ];
    return Made(
      kind: MadeKind.weak,
      title: tr('Weak places'),
      count: found.weak.length,
      noteIds: {for (final w in found.weak) w.noteId},
      text: lines.isEmpty ? 'Nothing is weak, or nothing was practised yet.' : 'Weak places, the weakest first:\n${lines.join('\n')}',
    );
  }

  // ---- study sessions

  Future<Made> _sessions(MakerCall call, AiCancel cancel) async {
    final open = await _open(call.noteIds);
    final p = planner ?? (throw StateError(tr('Study plans are not available here.')));
    // (they are read after the app is up: with an empty list a second plan would be drafted for an exam that has one)
    await p.ensureLoaded();
    final today = DateTime(_now().year, _now().month, _now().day);
    final found = [
      for (final e in p.plans)
        if (!e.exam.isBefore(today) &&
            (call.day == null || DateUtils.dateOnly(e.exam) == call.day) &&
            (e.units.any((u) => u.included && open.containsKey(u.noteId)) || (e.cardSources?.any(open.containsKey) ?? false)))
          e,
    ]..sort((a, b) => a.exam.compareTo(b.exam));
    final plan = found.firstOrNull;
    final StudyProposal proposal;
    if (plan != null) {
      proposal = await p.propose(plan);
    } else {
      final day = call.day ?? (throw StateError(tr('There is no study plan for these notes yet. Say when the exam is.')));
      if (day.isBefore(today)) throw StateError(tr('The exam day is in the past.'));
      proposal = await _draft(p, {...open.keys}, day, call.title, call.minutes);
    }
    _stopped(cancel);
    final still = await _open(call.noteIds);
    // (a plan is often named after its material: not by the name of a note that may not be read)
    final locked = [for (final n in await notes.listNotes()) if (n.locked && n.title.trim().length >= 3) StudentContextSource.oneLine(n.title).toLowerCase()];
    var name = StudentContextSource.oneLine(proposal.entry.name);
    if (name.isEmpty || locked.any(name.toLowerCase().contains)) name = tr('Exam');
    final day = MakerCall.dayText(proposal.entry.exam);
    // (the name of a plan may come from any of its notes: all of them are listed, so that a later lock is found)
    final about = await readable({...still.keys, for (final u in proposal.entry.units) u.noteId, ...?proposal.entry.cardSources});
    return Made(
      kind: MadeKind.sessions,
      id: plan?.id,
      title: name,
      count: proposal.sessions.length,
      noteIds: about,
      madeIds: plan != null ? const [] : ['day:$day', if (call.minutes != null) 'minutes:${call.minutes}'],
      text: 'A proposal of ${proposal.sessions.length} study sessions until the exam on $day is ready. Nothing is written: the person looks at it and approves it first. They see the sessions with their days on a card below your answer: say in a sentence or two that they can look at it there, and write no plan of your own.',
    );
  }

  Future<StudyProposal> _draft(StudyPlanner p, Set<String> noteIds, DateTime day, String? title, int? minutes) async {
    final open = await _open(noteIds);
    final units = [for (final id in open.keys) ...await p.unitsOf(id)];
    final still = await readable(noteIds);
    units.removeWhere((u) => !still.contains(u.noteId));
    if (units.isEmpty) throw StateError(tr('Nothing to study was found in that note.'));
    var draft = p.draft(name: title ?? (open.length == 1 ? open.values.single : tr('Exam')), exam: day).copyWith(units: units, cardSources: () => still);
    if (minutes != null) draft = draft.copyWith(maxPerDay: minutes.clamp(15, MakerCall.maxMinutes));
    return p.propose(draft);
  }

  /// The proposal behind [made] of kind [MadeKind.sessions], worked out again, for the screen where the person approves it
  /// (`StudyProposalPage(planner: planner, proposal: it, unsaved: made.id == null)`); only that screen's button writes. Null: the
  /// plan or the notes it is about are not there any more.
  Future<StudyProposal?> proposalOf(Made made) async {
    final p = planner;
    if (p == null || made.kind != MadeKind.sessions) return null;
    await p.ensureLoaded();
    if (made.id != null) {
      final plan = p.plans.where((e) => e.id == made.id).firstOrNull;
      return plan == null ? null : p.propose(plan);
    }
    String? value(String key) => made.madeIds.where((m) => m.startsWith('$key:')).map((m) => m.substring(key.length + 1)).firstOrNull;
    final day = MakerCall.parseDay(value('day'));
    final open = await readable(made.noteIds);
    if (day == null || open.isEmpty) return null;
    return _draft(p, open, day, made.title, int.tryParse(value('minutes') ?? ''));
  }

  // ---- undo

  @override
  Future<bool> undo(Made made) async {
    if (made.kind == MadeKind.weak || made.kind == MadeKind.sessions) return true;
    // (what was made from a note that is locked is put away with it: it cannot be looked at)
    final shut = await notes.locks.hidden.closedNow();
    for (final id in made.noteIds) {
      if (shut.contains(id) || await notes.locks.lockModeOf(id) != 0) throw StateError(tr('A note this was made from is locked, so it stays.'));
    }
    switch (made.kind) {
      case MadeKind.weak || MadeKind.sessions:
        return true;
      case MadeKind.quiz:
        final id = made.id;
        if (id == null || made.madeIds.isEmpty) return true;
        final quiz = await quizzes.load(id);
        if (quiz == null) return true;
        if (quiz.attempts.isNotEmpty || !listEquals(await _rowsOf(id), [...made.madeIds]..sort())) return false;
        await quizzes.delete(id);
        return true;
      case MadeKind.exam:
        return _undoExam(made);
      case MadeKind.cards:
        return _removeUnused(made.madeIds.toSet());
      case MadeKind.text:
        return _undoText(made);
    }
  }

  /// Removes the cards among [ids] that were not answered, changed, moved or set aside; false when one was.
  Future<bool> _removeUnused(Set<String> ids) async {
    if (ids.isEmpty) return true;
    final have = await cards.byIds(ids);
    final meta = await cards.learning.allCardMeta();
    bool used(ReviewCard c) =>
        c.schedule.reps > 0 || c.schedule.lapses > 0 || c.schedule.lastReview != null || (c.card.media?['rev'] != null) || meta[c.id]?.deckId != null || (meta[c.id]?.suspended ?? false);
    final gone = [for (final c in have.values) if (!used(c)) c.id];
    if (gone.isNotEmpty) await cards.removeAll(gone);
    return gone.length == have.length;
  }

  Future<bool> _undoExam(Made made) async {
    final id = made.id;
    if (id == null) return true;
    final exam = await exams.load(id);
    if (exam == null) return true;
    if (exam.started || exam.finished || exam.answers.isNotEmpty || exam.marks.isNotEmpty || exam.pictures.isNotEmpty) return false;
    await exams.markRemoved(exam.id);
    final others = {for (final e in await exams.all()) if (e.id != exam.id) ...e.cardIds};
    final mine = {...made.madeIds}.intersection(exam.made).difference(others);
    return _removeUnused(mine);
  }

  Future<bool> _undoText(Made made) async {
    final mark = made.madeIds.firstOrNull;
    if (mark == null) return true;
    final at = mark.lastIndexOf('@');
    final colon = mark.indexOf(':');
    final version = int.tryParse(mark.substring(at + 1));
    if (at < 0 || colon < 0) return true;
    final what = mark.substring(colon + 1, at);
    if (mark.startsWith('ai:')) {
      final noteId = made.id;
      final kind = NoteAiKind.byId(what);
      if (noteId == null || kind == null) return true;
      final noteAi = NoteAi(notes, ai);
      final row = await noteAi.saved(noteId, kind);
      if (row == null) return true;
      if (row.byHand || row.createdAt.millisecondsSinceEpoch != version) return false;
      await noteAi.delete(noteId, kind);
      return true;
    }
    final item = await quizzes.store.get(what);
    if (item == null) return true;
    if (item.hlc != version) return false;
    await quizzes.store.remove(what);
    return true;
  }
}
