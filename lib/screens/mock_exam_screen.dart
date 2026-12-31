import '../util/user_message.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/flashcards.dart';
import '../ai/spaced_repetition.dart';
import '../ink/pad_reading.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/grades.dart';
import '../review/mock_exam.dart';
import '../review/mastery.dart' show MasteryIndex;
import '../review/mastery_repository.dart';
import '../review/mock_paper.dart';
import '../review/problem_sheet.dart';
import '../review/unsolved_problems.dart';
import '../pdf/question_split.dart';
import '../review/study_generate.dart' show StudyMaterialMaker;
import 'exam_questions.dart';
import 'card_picture.dart';
import 'study_card.dart' show CardFaceText;
import 'written_answer.dart';

/// What a practice exam can use besides the cards of a course.
class ExamTools {
  /// The PDF notes of the course and their pages, for an exam made of a past paper (null: not offered).
  final PaperReader? papers;

  /// Writes exam questions with an AI model (null: not offered; it is only offered while a model is ready).
  final StudyMaterialMaker? maker;

  /// Where each marked question is kept as evidence of what is known at its place (null: not kept).
  final MasteryRepository? mastery;

  const ExamTools({this.papers, this.maker, this.mastery});
}

/// Where the questions of a practice exam come from.
enum ExamSource { cards, paper, assistant }

/// Runs [work] with a waiting message on the screen.
Future<T?> _busy<T>(BuildContext context, String message, Future<T> work) async {
  final navigator = Navigator.of(context);
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('exam-busy'),
        content: Row(children: [const CircularProgressIndicator.adaptive(), const SizedBox(width: 16), Expanded(child: Text.verbatim(message))]),
      ),
    ),
  ));
  try {
    return await work;
  } finally {
    navigator.pop();
  }
}

/// Asks where the questions of a practice exam come from and how long it is, and starts one for the notes [noteIds] (the notes of
/// the course [course]) and the decks [decks]: their cards (the weak and overdue ones are the most likely), the pages of a past paper
/// (a PDF note), questions an AI model writes from the notes, or cards picked and written by hand. When there is nothing to choose
/// from, the questions are chosen by hand.
Future<void> startMockExam(
  BuildContext context, {
  Course? course,
  required String title,
  List<String> noteIds = const [],
  Set<String> decks = const {},
  required CardRepository cards,
  required MockExamRepository exams,
  required CourseRepository courses,
  ExamTools tools = const ExamTools(),
  DateTime Function()? clock,
}) async {
  final now = (clock ?? DateTime.now)();
  final all = await examPool(cards, noteIds: noteIds, decks: decks);
  final papers = tools.papers == null ? const <PaperNote>[] : await tools.papers!.pdfNotes(noteIds);
  final maker = tools.maker != null && tools.maker!.ready ? tools.maker : null;
  final unsolved = tools.papers == null ? const <UnsolvedProblem>[] : await unsolvedProblems(ProblemSheetRepository(cards.learning), noteIds.toSet());
  var withUnsolved = false;
  if (!context.mounted) return;
  final sources = [
    if (all.length >= 2) ExamSource.cards,
    if (papers.isNotEmpty) ExamSource.paper,
    if (maker != null && noteIds.isNotEmpty) ExamSource.assistant,
  ];
  Future<void> byHand() => editExamQuestions(context, cards: cards, exams: exams, courses: courses, tools: tools, courseId: course?.folderId, title: title, clock: clock);
  if (sources.isEmpty) return byHand();
  var source = sources.first;
  int defaultCount(ExamSource x) => x == ExamSource.cards ? [5, 10, 20, 30].lastWhere((n) => n <= all.length, orElse: () => all.length.clamp(2, 5)) : 5;
  var count = defaultCount(source);
  var minutes = count * 2;
  var paper = papers.firstOrNull;
  var pages = const RangeValues(1, 1);
  void useCount(int n) {
    count = n;
    minutes = source == ExamSource.paper ? (n * 15).clamp(1, 180) : n * 2;
  }

  void usePaper(PaperNote? p) {
    paper = p;
    pages = RangeValues(1, p == null ? 1 : p.pages.clamp(1, 12).toDouble());
    useCount((pages.end - pages.start).round() + 1);
  }

  if (source == ExamSource.paper) usePaper(paper);
  var picking = false;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Practice exam'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (sources.length > 1) ...[
            SegmentedButton<ExamSource>(
              key: const ValueKey('exam-source'),
              showSelectedIcon: false,
              segments: [
                for (final x in sources)
                  ButtonSegment(
                    value: x,
                    label: Text.verbatim(tr(switch (x) { ExamSource.cards => 'Cards', ExamSource.paper => 'Past paper', ExamSource.assistant => 'Written for you' }), key: ValueKey('exam-source-${x.name}')),
                  ),
              ],
              selected: {source},
              onSelectionChanged: (v) => setState(() {
                source = v.single;
                if (source == ExamSource.paper) {
                  usePaper(paper);
                } else {
                  useCount(defaultCount(source));
                }
              }),
            ),
            const SizedBox(height: 12),
          ],
          Text(
              switch (source) {
                ExamSource.cards => 'Questions are cards you already have, the ones you know least first. You answer with no help and a clock running, then mark yourself against the cards.',
                ExamSource.paper => 'Each question of the paper is one, or each page where the questions cannot be told apart. You answer with a clock running (on paper, or type notes), then mark each one yourself against the mark scheme. Those you miss stay as cards.',
                ExamSource.assistant => 'The assistant writes exam questions from the notes of this course, with a model answer for each. The ones you miss stay as cards.',
              },
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          if (source == ExamSource.paper) ...[
            DropdownButton<PaperNote>(
              key: const ValueKey('exam-paper'),
              isExpanded: true,
              value: paper,
              items: [for (final p in papers) DropdownMenuItem(value: p, child: Text.verbatim(p.title.trim().isEmpty ? tr('Untitled') : p.title, overflow: TextOverflow.ellipsis))],
              onChanged: (p) => setState(() => usePaper(p)),
            ),
            Text.verbatim(tr('Pages {from} to {to}', {'from': pages.start.round(), 'to': pages.end.round()})),
            RangeSlider(
              key: const ValueKey('exam-pages'),
              values: pages,
              min: 1,
              max: paper!.pages.toDouble().clamp(2, 100000),
              divisions: (paper!.pages - 1).clamp(1, 1000),
              onChanged: (v) => setState(() {
                // (at most 30 pages: each is a picture that is kept while the exam lasts)
                pages = v.end - v.start > 29 ? RangeValues(v.start, v.start + 29) : v;
                useCount((pages.end - pages.start).round() + 1);
              }),
            ),
          ] else ...[
            Text.verbatim(tr('Questions: {n}', {'n': count})),
            Slider.adaptive(
              key: const ValueKey('exam-count'),
              value: count.toDouble().clamp(2, source == ExamSource.assistant ? 10 : all.length.clamp(2, 50).toDouble()),
              min: 2,
              max: source == ExamSource.assistant ? 10 : all.length.clamp(2, 50).toDouble(),
              divisions: ((source == ExamSource.assistant ? 10 : all.length.clamp(2, 50)) - 2).clamp(1, 48),
              onChanged: (v) => setState(() => useCount(v.round())),
            ),
          ],
          if (unsolved.isNotEmpty)
            CheckboxListTile.adaptive(
              key: const ValueKey('exam-unsolved'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: withUnsolved,
              title: Text.verbatim(tr('Add the sheet problems you have not solved ({n})', {'n': unsolved.length})),
              onChanged: (v) => setState(() {
                withUnsolved = v ?? false;
                minutes = (minutes + (withUnsolved ? 1 : -1) * 10 * unsolved.length).clamp(1, 180);
              }),
            ),
          Text.verbatim(tr('Time: {n} minutes', {'n': minutes})),
          Slider.adaptive(
            key: const ValueKey('exam-minutes'),
            value: minutes.clamp(1, 180).toDouble(),
            min: 1,
            max: 180,
            onChanged: (v) => setState(() => minutes = v.round()),
          ),
          TextButton.icon(
            key: const ValueKey('exam-by-hand'),
            icon: const Icon(Symbols.edit_note),
            label: const Text('Choose or write the questions'),
            onPressed: () {
              picking = true;
              Navigator.pop(context, false);
            },
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('exam-start'), onPressed: () => Navigator.pop(context, true), child: const Text('Start')),
        ],
      ),
    ),
  );
  if (picking && context.mounted) return byHand();
  if (go != true || !context.mounted) return;

  final ids = <String>[];
  final made = <String>{};
  try {
    switch (source) {
      case ExamSource.cards:
        ids.addAll([for (final c in pickQuestions(all, count, now: now)) c.id]);
      case ExamSource.paper:
        final p = paper!;
        final from = pages.start.round() - 1, to = pages.end.round() - 1;
        final drawn = await _busy(context, tr('Drawing the pages of the paper...'), _paperQuestions(tools.papers!, p.id, from, to));
        if (drawn == null || drawn.isEmpty) throw StateError(tr('The pages of this PDF could not be drawn.'));
        final before = {for (final c in await cards.all(source: p.id)) c.id};
        final made0 = <Flashcard>[];
        for (final page in drawn) {
          final picture = await cards.putPicture(page.picture.png, width: page.picture.width, height: page.picture.height);
          made0.add(RegionCard(picture: picture, width: page.picture.width, height: page.picture.height, note: p.id, page: page.page)
              .card(answer: tr('Check your answer against the mark scheme.')));
        }
        await cards.addAll(p.id, made0);
        for (final c in made0) {
          final id = CardRepository.idOf(p.id, c.identity);
          ids.add(id);
          if (!before.contains(id)) made.add(id);
        }
      case ExamSource.assistant:
        final written = await _busy(context, tr('The assistant is writing the questions...'), maker!.makeExamQuestions(noteIds, count));
        if (written == null || written.isEmpty) throw StateError(tr('The assistant did not write any questions. Try again.'));
        for (final note in {for (final w in written) w.noteId}) {
          final kept = await keepExamCards(cards, note, [for (final w in written) if (w.noteId == note) w.card]);
          ids.addAll([for (final id in kept.ids) if (!ids.contains(id)) id]);
          made.addAll(kept.made);
        }
    }
    if (withUnsolved && context.mounted) {
      final wanted = <String, Set<String>>{};
      for (final u in unsolved.take(30)) {
        (wanted[u.sheet.noteId] ??= {}).add(u.problem.id);
      }
      final more = await _busy(context, tr('Drawing the pages of the paper...'), questionCards(tools.papers!, cards, wanted));
      if (more != null) {
        ids.addAll([for (final id in more.ids) if (!ids.contains(id)) id]);
        made.addAll(more.made);
      }
    }
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the exam: {error}', {'error': userMessage(e)})), duration: const Duration(seconds: 8)));
    return;
  }
  final exam = await saveMockExam(cards, exams, courseId: course?.folderId, title: title, minutes: minutes, ids: ids, made: made, startedAt: now);
  if (!context.mounted) return;
  await openMockExam(context, exam: exam, cards: cards, exams: exams, courses: courses, tools: tools, clock: clock);
}

/// The questions of the paper [noteId] that begin on the pages [from] to [to], each with the page it begins on: those read from its
/// numbering, or else each of the pages.
Future<List<({PaperPage picture, int page})>> _paperQuestions(PaperReader reader, String noteId, int from, int to) async {
  final split = splitSheet(await reader.lines(noteId));
  final wanted = [for (var i = 0; i < split.cuts.length; i++) if (split.cuts[i].page >= from && split.cuts[i].page <= to) i];
  if (split.cuts.length >= 2 && wanted.isNotEmpty) {
    final drawn = await reader.questions(noteId, split.cuts, wanted.take(30));
    if (drawn.isNotEmpty) return [for (final d in drawn) (picture: d.picture, page: split.cuts[d.index].page)];
  }
  final drawn = await reader.pages(noteId, from, to);
  return [for (final (i, p) in drawn.indexed) (picture: p, page: from + i)];
}

/// The cards of the questions [wanted] (ids of problems, by the note they are in): each a picture of the question, kept on the
/// question so that what marking it shows goes to the places it is about.
Future<({List<String> ids, Set<String> made})> questionCards(PaperReader reader, CardRepository cards, Map<String, Set<String>> wanted) async {
  final sheets = ProblemSheetRepository(cards.learning);
  final ids = <String>[];
  final made = <String>{};
  for (final MapEntry(key: noteId, value: questions) in wanted.entries) {
    final sheet = await sheets.of(noteId);
    if (sheet == null) continue;
    final drawn = await reader.questions(noteId, sheet.cuts, [for (var i = 0; i < sheet.problems.length; i++) if (questions.contains(sheet.problems[i].id)) i], pages: sheet.pages > 0 ? sheet.pages : null);
    for (final d in drawn) {
      final question = sheet.problems[d.index];
      final picture = await cards.putPicture(d.picture.png, width: d.picture.width, height: d.picture.height);
      final Flashcard card = RegionCard(picture: picture, width: d.picture.width, height: d.picture.height, note: noteId, page: question.cut.page).card(answer: tr('Check your answer against the mark scheme.'));
      final kept = await keepExamCards(cards, noteId, [card]);
      ids.addAll([for (final id in kept.ids) if (!ids.contains(id)) id]);
      made.addAll(kept.made);
      await sheets.setCard(question, kept.ids.first);
    }
  }
  return (ids: ids, made: made);
}

/// Opens an exam that is under way, to be marked, or marked.
Future<void> openMockExam(BuildContext context,
        {required MockExam exam, required CardRepository cards, required MockExamRepository exams, required CourseRepository courses, ExamTools tools = const ExamTools(), DateTime Function()? clock}) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, mastery: tools.mastery, clock: clock)));

/// Draws the page of a picture question again, when its picture is not on this device (null: it cannot be).
Future<Flashcard?> _redraw(ExamTools tools, CardRepository cards, RegionCard region) async {
  final note = region.note, page = region.page;
  if (tools.papers == null || note == null || page == null) return null;
  final drawn = await tools.papers!.pages(note, page, page);
  if (drawn.isEmpty) return null;
  final p = drawn.single;
  final picture = await cards.putPicture(p.png, width: p.width, height: p.height);
  return RegionCard(picture: picture, width: p.width, height: p.height, note: note, page: page).card(answer: tr('Check your answer against the mark scheme.'));
}

/// Takes the same questions again (those of [exam], which keeps its result) and opens the new exam.
Future<void> retakeMockExam(BuildContext context,
    {required MockExam exam, required CardRepository cards, required MockExamRepository exams, required CourseRepository courses, ExamTools tools = const ExamTools(), DateTime Function()? clock}) async {
  final again = await composeExam(cards, exams,
      from: exam,
      picks: await examPicks(cards, exam),
      title: exam.title,
      minutes: exam.minutes,
      writtenDeck: tr('Practice exam questions'),
      now: (clock ?? DateTime.now)(),
      redraw: (region) => _redraw(tools, cards, region));
  if (!context.mounted) return;
  if (again == null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('None of the questions of this exam are left.'))));
    return;
  }
  await openMockExam(context, exam: again, cards: cards, exams: exams, courses: courses, tools: tools, clock: clock);
}

/// Picks and writes the questions of [exam], or of a new one (for the course [courseId], titled [title]), and opens a new one. An
/// exam not handed in is changed; one handed in stays as it is and a new one is taken.
Future<void> editExamQuestions(BuildContext context,
    {MockExam? exam,
    required CardRepository cards,
    required MockExamRepository exams,
    required CourseRepository courses,
    ExamTools tools = const ExamTools(),
    String? courseId,
    String title = '',
    DateTime Function()? clock}) async {
  final picks = exam == null ? const <ExamPick>[] : await examPicks(cards, exam);
  if (!context.mounted) return;
  final inPlace = exam != null && !exam.finished;
  final chosen = await Navigator.push<({List<ExamPick> picks, int minutes})>(context,
      MaterialPageRoute(builder: (_) => ExamQuestionsScreen(repository: NoteRepository(cards.database), cards: cards, picks: picks, minutes: exam?.minutes, start: !inPlace)));
  if (chosen == null || !context.mounted) return;
  final out = await composeExam(cards, exams,
      from: exam,
      picks: chosen.picks,
      title: exam?.title ?? title,
      minutes: chosen.minutes,
      courseId: courseId,
      writtenDeck: tr('Practice exam questions'),
      now: (clock ?? DateTime.now)(),
      redraw: (region) => _redraw(tools, cards, region));
  if (out == null || inPlace || !context.mounted) return;
  await openMockExam(context, exam: out, cards: cards, exams: exams, courses: courses, tools: tools, clock: clock);
}

/// A practice exam: first the questions with the clock, then marking each answer against its card, then the result. The cards you got
/// wrong come back in the review (again), the ones half right as hard; the score is kept with the course as a practice result.
class MockExamScreen extends StatefulWidget {
  final MockExam exam;
  final CardRepository cards;
  final MockExamRepository exams;
  final CourseRepository courses;

  /// Where each marked question is kept as evidence of what is known at its place (null: not kept).
  final MasteryRepository? mastery;
  final DateTime Function()? clock;

  /// What reads answers written on the pad; null: the readers of the app.
  final PadReader? reader;

  const MockExamScreen({super.key, required this.exam, required this.cards, required this.exams, required this.courses, this.mastery, this.clock, this.reader});

  @override
  State<MockExamScreen> createState() => _MockExamScreenState();
}

class _MockExamScreenState extends State<MockExamScreen> {
  late MockExam _exam = widget.exam;
  Map<String, ReviewCard> _byId = const {};
  int _at = 0;
  Timer? _tick;
  final _left = ValueNotifier<Duration>(Duration.zero);
  final _answer = TextEditingController();
  bool _applied = false;
  bool _loaded = false;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  // ---- answers written by hand
  /// Whether answers are written on a pad rather than typed.
  bool _write = false;

  /// The pads by card id; those whose writing is the answer (not typed over since), and those whose picture is not kept yet.
  final _pads = <String, PadAnswer>{};
  final _fromPad = <String>{}, _unkept = <String>{};
  final _padSeen = <String, int>{};
  /// The pictures being kept; null: none are.
  Future<void>? _keeping;
  late final PadReader _reader = widget.reader ?? padReaderOf(context);

  PadAnswer _padOf(String id) => _pads.putIfAbsent(id, () {
        final pad = PadAnswer(_reader);
        pad.addListener(() => _padChanged(id, pad));
        return pad;
      });

  void _padChanged(String id, PadAnswer pad) {
    // (nothing changes an answer once it was handed in, also not a reading that comes late)
    if (_exam.finished) return;
    if (pad.ink.revision != (_padSeen[id] ?? 0)) {
      _padSeen[id] = pad.ink.revision;
      _fromPad.add(id);
      _unkept.add(id);
    }
    if (_fromPad.contains(id)) _exam = _exam.copyWith(answers: {..._exam.answers, id: pad.text});
  }

  /// Keeps the pictures of what was written since the last time, and names them in the exam (which is saved by who calls this). Null when
  /// there is nothing to wait for: then going on and marking happen at once.
  Future<void>? _keepWritten() {
    if (_unkept.isEmpty) return _keeping;
    final before = _keeping;
    late final Future<void> job;
    job = () async {
      await before;
      for (final id in [..._unkept]) {
        final pad = _pads[id];
        if (pad == null || !mounted) continue;
        _unkept.remove(id);
        try {
          final shot = await pictureOfAnswers(context, [pad]);
          final picture = shot == null ? null : await widget.cards.putPicture(shot.png, width: shot.width, height: shot.height);
          _exam = _exam.copyWith(pictures: {..._exam.pictures}..remove(id)..addAll({id: ?picture}));
        } catch (e) {
          debugPrint('keeping the picture of a written answer failed: $e'); // (what it says is kept all the same)
        }
      }
      if (identical(_keeping, job)) _keeping = null;
    }();
    return _keeping = job;
  }

  @override
  void initState() {
    super.initState();
    _load();
    // (an exam that was made for the person without being started: the clock runs from when it is first opened)
    if (!_exam.finished && !_exam.started) {
      _exam = _exam.copyWith(startedAt: _now());
      unawaited(widget.exams.save(_exam));
    }
    _left.value = _exam.remaining(_now());
    if (!_exam.finished) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        _left.value = _exam.remaining(_now());
        if (_left.value.isNegative && !_exam.finished) unawaited(_handIn());
      });
    }
    _answer.addListener(() => _exam = _exam.copyWith(answers: {..._exam.answers, _id: _answer.text}));
  }

  String get _id => _exam.cardIds[_at];

  Future<void> _load() async {
    final all = await widget.cards.all();
    final wanted = _exam.cardIds.toSet();
    if (!mounted) return;
    setState(() {
      _byId = {for (final c in all) if (wanted.contains(c.id)) c.id: c};
      _loaded = true;
      _answer.text = _exam.answers[_id] ?? '';
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _left.dispose();
    _answer.dispose();
    for (final pad in _pads.values) {
      pad.dispose();
    }
    super.dispose();
  }

  Future<void> _go(int to) async {
    if (to < 0 || to >= _exam.cardIds.length) return;
    if (_keepWritten() case final kept?) await kept;
    await widget.exams.save(_exam);
    if (!mounted) return; // (left while it was being saved)
    setState(() {
      _at = to;
      _answer.text = _exam.answers[_id] ?? '';
    });
  }

  Future<void> _handIn() async {
    _tick?.cancel();
    setState(() {
      _exam = _exam.copyWith(finishedAt: _now());
      _at = 0;
    });
    if (_keepWritten() case final kept?) await kept;
    await widget.exams.save(_exam);
    if (mounted) setState(() {});
  }

  Future<void> _mark(Mark m) async {
    final id = _id; // (the question that was on the screen when it was tapped)
    if (_keeping case final kept?) await kept;
    if (!mounted) return;
    final marks = {..._exam.marks, id: m};
    // The next question comes at once, not after the save: a second tap meanwhile would mark this one again and leave the next one out.
    setState(() {
      _exam = _exam.copyWith(marks: marks);
      if (_id == id && !_exam.marked) {
        _at = [for (var i = 1; i <= _exam.cardIds.length; i++) (_at + i) % _exam.cardIds.length].firstWhere((i) => !marks.containsKey(_exam.cardIds[i]), orElse: () => _at);
      }
    });
    await widget.exams.save(_exam);
    if (_exam.marked) await _apply();
  }

  /// Once all are marked: the wrong cards come back again, the half right ones as hard, and the score is kept as a practice result.
  Future<void> _apply() async {
    if (_applied) return;
    _applied = true;
    final now = _now();
    // what each question showed of what is known, at the place of its card (a card of the graph, pictures or an Anki deck has none)
    final evidence = <MasteryEntry>[];
    for (final id in _exam.cardIds) {
      final card = _byId[id], mark = _exam.marks[id];
      if (card == null || mark == null || !MasteryIndex.isNoteSource(card.source)) continue;
      // (a question of a sheet or a past paper counts where it is about: the row names it, see `MasteryRepository`)
      final problem = await ProblemSheetRepository(widget.cards.learning).problemOfCard(card.source, id);
      evidence.add(MasteryEntry.now(card.source, mark.share, page: card.card.page, kind: MasteryEntry.mock, ref: problem ?? _exam.id, at: now));
    }
    await widget.mastery?.addAll(evidence);
    for (final id in _exam.cardIds) {
      final card = _byId[id];
      final mark = _exam.marks[id];
      if (card == null || mark == null || mark == Mark.right) continue;
      await widget.cards.review(card, mark == Mark.wrong ? Recall.again : Recall.hard, now: now);
      // (the card shows what was written when it was got wrong)
      if (_exam.pictures[id] case final picture?) await widget.cards.setInkPicture(id, picture);
    }
    // (questions made for this exam that were right need no card: only the mistakes stay)
    await removeRightQuestions(widget.cards, _exam);
    final course = widget.courses.of(_exam.courseId);
    if (course != null) {
      final part = Assessment(
        id: 'mock-${_exam.id}',
        name: _exam.title,
        kind: 'exam',
        weight: 1,
        due: now,
        grade: course.scale.rounded(course.scale.fromFraction(_exam.score!)),
        counts: false,
      );
      await widget.courses.save(course.copyWith(parts: [for (final p in course.parts) if (p.id != part.id) p, part]));
    }
    if (mounted) setState(() {});
  }

  static String _clock(Duration d) {
    final s = d.isNegative ? 0 : d.inSeconds;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// What was answered to [card]: the picture of what was written and what was typed or read; [orElse] when there is neither.
  Widget _given({required String card, required Widget orElse}) {
    final said = _exam.answers[card] ?? '', picture = _exam.pictures[card];
    if (picture == null && said.trim().isEmpty) return orElse;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (picture != null) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: KeptInkPicture(cards: widget.cards, id: picture)),
      if (said.trim().isNotEmpty) Text.verbatim(said, key: const ValueKey('exam-given')),
    ]);
  }

  /// [build] with whether writing that is an answer is still being read, again whenever that changes.
  Widget _whenRead(Widget Function(bool reading) build) {
    if (_write) _padOf(_id);
    return ListenableBuilder(listenable: Listenable.merge(_pads.values.toList()), builder: (context, _) => build(_fromPad.any((id) => _pads[id]!.busy)));
  }

  Widget _face(ReviewCard? c, {required bool front, required Color color}) {
    if (c == null) return Text('This card was deleted.', style: TextStyle(color: color));
    final (f, b) = c.card.faces;
    final region = RegionCard.of(c.card);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (region != null && !(front && region.reverse))
        ConstrainedBox(constraints: const BoxConstraints(maxHeight: 320), child: CardPicture(cards: widget.cards, region: region, front: front)),
      if ((front ? f : b).trim().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: CardFaceText(front ? f : b, color: color, fontSize: 18)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final n = _exam.cardIds.length;
    if (!_loaded && n > 0) return Scaffold(appBar: AppBar(title: Text.verbatim(_exam.title)), body: const Center(child: CircularProgressIndicator.adaptive()));
    if (_exam.marked) return _result(context);
    final marking = _exam.finished;
    final card = _byId[_id];
    return Scaffold(
      appBar: AppBar(
        title: Text.verbatim(marking ? tr('Mark your answers') : _exam.title),
        automaticallyImplyLeading: marking || !_exam.started,
        actions: [
          if (!marking)
            ValueListenableBuilder<Duration>(
              valueListenable: _left,
              builder: (context, left, _) => Padding(
                padding: const EdgeInsetsDirectional.only(end: 16),
                child: Center(child: Text.verbatim(_clock(left), key: const ValueKey('exam-clock'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: left.inMinutes < 5 ? scheme.error : null))),
              ),
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (i, id) in _exam.cardIds.indexed)
            ChoiceChip(
              key: ValueKey('exam-q-$i'),
              label: Text.verbatim('${i + 1}${_exam.flagged.contains(id) ? ' ⚑' : ''}'),
              selected: i == _at,
              avatar: marking && _exam.marks.containsKey(id) ? const Icon(Symbols.check, size: 14) : null,
              onSelected: (_) => _go(i),
            ),
        ]),
        const SizedBox(height: 16),
        // (a Wrap: on a phone, and with large text, the switch goes under the line instead of squeezing it)
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          Text.verbatim(tr('Question {n} of {total}', {'n': _at + 1, 'total': n}), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          if (!marking)
            _whenRead((reading) => TypeWriteSwitch(
                write: _write,
                onChanged: _pads[_id]?.busy == true
                    ? null
                    : (v) => setState(() {
                          _write = v;
                          if (!v) _answer.text = _exam.answers[_id] ?? '';
                        }))),
        ]),
        const SizedBox(height: 8),
        Container(
          key: const ValueKey('exam-question'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(8)),
          child: _face(card, front: true, color: scheme.onPrimaryContainer),
        ),
        const SizedBox(height: 12),
        if (!marking) ...[
          if (_write) ...[
            WrittenAnswer(key: ValueKey('written-$_id'), answer: _padOf(_id), settings: widget.exams.settings),
            // (an exam taken up again: the writing itself is gone, its picture and what it said are not)
            ListenableBuilder(
              listenable: _padOf(_id),
              builder: (context, _) => _padOf(_id).ink.isEmpty && !_fromPad.contains(_id) ? _given(card: _id, orElse: const SizedBox.shrink()) : const SizedBox.shrink(),
            ),
          ] else
            TextField(
              key: const ValueKey('exam-answer'),
              controller: _answer,
              minLines: 3,
              maxLines: 8,
              onChanged: (_) => _fromPad.remove(_id),
              decoration: InputDecoration(labelText: tr('Your answer'), border: const OutlineInputBorder()),
            ),
          Row(children: [
            // (the button gives way to the arrows on a narrow phone)
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('exam-flag'),
                  icon: Icon(_exam.flagged.contains(_id) ? Symbols.flag : Symbols.outlined_flag),
                  label: const Text('Come back to this'),
                  onPressed: () => setState(() => _exam = _exam.copyWith(flagged: _exam.flagged.contains(_id) ? ({..._exam.flagged}..remove(_id)) : {..._exam.flagged, _id})),
                ),
              ),
            ),
            IconButton(tooltip: tr('Previous'), icon: const Icon(Symbols.chevron_left), onPressed: _at > 0 ? () => _go(_at - 1) : null),
            IconButton(tooltip: tr('Next'), icon: const Icon(Symbols.chevron_right), onPressed: _at < n - 1 ? () => _go(_at + 1) : null),
          ]),
          const SizedBox(height: 8),
          _whenRead((reading) => FilledButton(key: const ValueKey('exam-hand-in'), onPressed: reading ? null : _handIn, child: Text(reading ? 'Reading...' : 'Hand in'))),
        ] else ...[
          Text('Your answer', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          _given(card: _id, orElse: Text.verbatim(tr('(nothing written)'), key: const ValueKey('exam-given'))),
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('exam-solution'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: scheme.tertiaryContainer, borderRadius: BorderRadius.circular(8)),
            child: _face(card, front: false, color: scheme.onTertiaryContainer),
          ),
          const SizedBox(height: 12),
          Row(children: [
            for (final (m, label, key) in [(Mark.wrong, 'Wrong', 'exam-mark-wrong'), (Mark.partly, 'Partly', 'exam-mark-partly'), (Mark.right, 'Right', 'exam-mark-right')])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: (m == _exam.marks[_id] ? FilledButton.new : FilledButton.tonal)(key: ValueKey(key), onPressed: () => _mark(m), child: Text(label)),
                ),
              ),
          ]),
        ],
      ]),
    );
  }

  Widget _result(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = _exam.score!;
    final course = widget.courses.of(_exam.courseId);
    final wrong = _exam.cardIds.where((id) => _exam.marks[id] != Mark.right).length;
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(_exam.title)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text.verbatim('${(score * 100).round()} %', key: const ValueKey('exam-score'), style: Theme.of(context).textTheme.displaySmall?.copyWith(color: scheme.primary)),
        if (course != null) Text.verbatim(tr('That would be a {g} on your scale.', {'g': gradeTextFor(course.scale, score)}), key: const ValueKey('exam-grade')),
        const SizedBox(height: 8),
        Text.verbatim(
          wrong == 0 ? tr('You got every question right.') : trCount(wrong, '{n} question comes back in your card reviews.', '{n} questions come back in your card reviews.'),
          key: const ValueKey('exam-summary'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        if (course != null) Text('The result is kept with the course as a practice exam; it does not count towards the grade.', style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 16),
        for (final (i, id) in _exam.cardIds.indexed)
          ListTile(
            key: ValueKey('exam-result-$i'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(switch (_exam.marks[id]!) { Mark.right => Symbols.check_circle, Mark.partly => Symbols.contrast, Mark.wrong => Symbols.cancel }),
            title: Text.verbatim((_byId[id]?.card ?? _exam.inline[id]?.card)?.faces.$1.replaceAll(RegExp(r'[*_`]'), '') ?? tr('This card was deleted.'), maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
        const SizedBox(height: 16),
        FilledButton(key: const ValueKey('exam-done'), onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ]),
    );
  }
}

/// The grade a share of the points makes on [scale], as text.
String gradeTextFor(GradeScale scale, double share) {
  final g = scale.rounded(scale.fromFraction(share));
  final s = g.toStringAsFixed(scale.step >= 1 ? 0 : 2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : s;
}
