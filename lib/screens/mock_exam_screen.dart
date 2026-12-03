import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/flashcards.dart';
import '../ai/spaced_repetition.dart';
import '../data/card_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/grades.dart';
import '../review/mock_exam.dart';
import '../review/mock_paper.dart';
import '../review/study_generate.dart' show StudyMaterialMaker;
import '../review/study_material.dart' show StudyUnit;
import 'card_picture.dart';
import 'study_card.dart' show CardFaceText;

/// What a practice exam can use besides the cards of a course.
class ExamTools {
  /// The PDF notes of the course and their pages, for an exam made of a past paper (null: not offered).
  final PaperReader? papers;

  /// Writes exam questions with an AI model (null: not offered; it is only offered while a model is ready).
  final StudyMaterialMaker? maker;

  /// Tells the study plans which notes the exam went badly on; gives the parts of the plans that now count as harder (null: no plans).
  final Future<List<StudyUnit>> Function(Set<String> noteIds)? onWeak;

  const ExamTools({this.papers, this.maker, this.onWeak});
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

/// Asks where the questions of a practice exam come from and how long it is, and starts one for the notes [noteIds] (the notes of a
/// course): its cards (the weak and overdue ones are the most likely), the pages of a past paper (a PDF note of the course), or
/// questions an AI model writes from the notes. Nothing is started when there is nothing to ask.
Future<void> startMockExam(
  BuildContext context, {
  required Course course,
  required String title,
  required List<String> noteIds,
  required CardRepository cards,
  required MockExamRepository exams,
  required CourseRepository courses,
  ExamTools tools = const ExamTools(),
  DateTime Function()? clock,
}) async {
  final now = (clock ?? DateTime.now)();
  final all = [for (final id in noteIds) ...await cards.all(source: id)];
  final papers = tools.papers == null ? const <PaperNote>[] : await tools.papers!.pdfNotes(noteIds);
  final maker = tools.maker != null && tools.maker!.ready ? tools.maker : null;
  if (!context.mounted) return;
  final sources = [
    if (all.length >= 2) ExamSource.cards,
    if (papers.isNotEmpty) ExamSource.paper,
    if (maker != null && noteIds.isNotEmpty) ExamSource.assistant,
  ];
  if (sources.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('A practice exam needs at least two cards from the notes of this course.'))));
    return;
  }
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
                ExamSource.cards => 'Questions are cards of this course, the ones you know least first. You answer with no help and a clock running, then mark yourself against the cards.',
                ExamSource.paper => 'Each page of the paper is a question. You answer with a clock running (on paper, or type notes), then mark each page yourself against the mark scheme. The pages you miss stay as cards.',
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
          Text.verbatim(tr('Time: {n} minutes', {'n': minutes})),
          Slider.adaptive(
            key: const ValueKey('exam-minutes'),
            value: minutes.clamp(1, 180).toDouble(),
            min: 1,
            max: 180,
            onChanged: (v) => setState(() => minutes = v.round()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('exam-start'), onPressed: () => Navigator.pop(context, true), child: const Text('Start')),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;

  final ids = <String>[];
  final made = <String>{};
  try {
    switch (source) {
      case ExamSource.cards:
        ids.addAll([for (final c in pickQuestions(all, count, now: now)) c.id]);
      case ExamSource.paper:
        final p = paper!;
        final drawn = await _busy(context, tr('Drawing the pages of the paper...'), tools.papers!.pages(p.id, pages.start.round() - 1, pages.end.round() - 1));
        if (drawn == null || drawn.isEmpty) throw StateError(tr('The pages of this PDF could not be drawn.'));
        final before = {for (final c in await cards.all(source: p.id)) c.id};
        final made0 = <Flashcard>[];
        for (final (i, page) in drawn.indexed) {
          final picture = await cards.putPicture(page.png, width: page.width, height: page.height);
          made0.add(RegionCard(picture: picture, width: page.width, height: page.height, note: p.id, page: pages.start.round() - 1 + i)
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
          final before = {for (final c in await cards.all(source: note)) c.id};
          final mine = [for (final w in written) if (w.noteId == note) w.card];
          await cards.addAll(note, mine);
          for (final c in mine) {
            final id = CardRepository.idOf(note, c.identity);
            if (!ids.contains(id)) ids.add(id);
            if (!before.contains(id)) made.add(id);
          }
        }
    }
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the exam: {error}', {'error': e})), duration: const Duration(seconds: 8)));
    return;
  }
  if (!context.mounted) return;
  final exam = MockExam(
    id: now.microsecondsSinceEpoch.toRadixString(36),
    courseId: course.folderId,
    title: title,
    minutes: minutes,
    cardIds: ids,
    made: made,
    startedAt: now,
  );
  await exams.save(exam);
  if (!context.mounted) return;
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, onWeak: tools.onWeak, clock: clock)));
}

/// A practice exam: first the questions with the clock, then marking each answer against its card, then the result. The cards you got
/// wrong come back in the review (again), the ones half right as hard; the score is kept with the course as a practice result.
class MockExamScreen extends StatefulWidget {
  final MockExam exam;
  final CardRepository cards;
  final MockExamRepository exams;
  final CourseRepository courses;

  /// Tells the study plans which notes the exam went badly on; gives the parts of the plans that now count as harder (null: no plans).
  final Future<List<StudyUnit>> Function(Set<String> noteIds)? onWeak;
  final DateTime Function()? clock;

  const MockExamScreen({super.key, required this.exam, required this.cards, required this.exams, required this.courses, this.onWeak, this.clock});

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
  List<StudyUnit> _harder = const [];

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _load();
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
      _answer.text = _exam.answers[_id] ?? '';
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _left.dispose();
    _answer.dispose();
    super.dispose();
  }

  Future<void> _go(int to) async {
    if (to < 0 || to >= _exam.cardIds.length) return;
    await widget.exams.save(_exam);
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
    await widget.exams.save(_exam);
  }

  Future<void> _mark(Mark m) async {
    final marks = {..._exam.marks, _id: m};
    setState(() => _exam = _exam.copyWith(marks: marks));
    await widget.exams.save(_exam);
    if (_exam.marked) {
      await _apply();
    } else {
      final next = [for (var i = 1; i <= _exam.cardIds.length; i++) (_at + i) % _exam.cardIds.length].firstWhere((i) => !marks.containsKey(_exam.cardIds[i]), orElse: () => _at);
      setState(() => _at = next);
    }
  }

  /// Once all are marked: the wrong cards come back again, the half right ones as hard, and the score is kept as a practice result.
  Future<void> _apply() async {
    if (_applied) return;
    _applied = true;
    final now = _now();
    for (final id in _exam.cardIds) {
      final card = _byId[id];
      final mark = _exam.marks[id];
      if (card == null || mark == null || mark == Mark.right) continue;
      await widget.cards.review(card, mark == Mark.wrong ? Recall.again : Recall.hard, now: now);
    }
    // (questions made for this exam that were right need no card: only the mistakes stay)
    for (final id in _exam.made) {
      if (_exam.marks[id] == Mark.right) await widget.cards.remove(id);
    }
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
    final weak = weakSources(_exam, {for (final c in _byId.values) c.id: c.source});
    if (weak.isNotEmpty && widget.onWeak != null) _harder = await widget.onWeak!(weak);
    if (mounted) setState(() {});
  }

  static String _clock(Duration d) {
    final s = d.isNegative ? 0 : d.inSeconds;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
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
    if (_byId.isEmpty && n > 0) return Scaffold(appBar: AppBar(title: Text.verbatim(_exam.title)), body: const Center(child: CircularProgressIndicator.adaptive()));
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
        Text.verbatim(tr('Question {n} of {total}', {'n': _at + 1, 'total': n}), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        const SizedBox(height: 8),
        Container(
          key: const ValueKey('exam-question'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(8)),
          child: _face(card, front: true, color: scheme.onPrimaryContainer),
        ),
        const SizedBox(height: 12),
        if (!marking) ...[
          TextField(
            key: const ValueKey('exam-answer'),
            controller: _answer,
            minLines: 3,
            maxLines: 8,
            decoration: InputDecoration(labelText: tr('Your answer'), border: const OutlineInputBorder()),
          ),
          Row(children: [
            TextButton.icon(
              key: const ValueKey('exam-flag'),
              icon: Icon(_exam.flagged.contains(_id) ? Symbols.flag : Symbols.outlined_flag),
              label: const Text('Come back to this'),
              onPressed: () => setState(() => _exam = _exam.copyWith(flagged: _exam.flagged.contains(_id) ? ({..._exam.flagged}..remove(_id)) : {..._exam.flagged, _id})),
            ),
            const Spacer(),
            IconButton(tooltip: tr('Previous'), icon: const Icon(Symbols.chevron_left), onPressed: _at > 0 ? () => _go(_at - 1) : null),
            IconButton(tooltip: tr('Next'), icon: const Icon(Symbols.chevron_right), onPressed: _at < n - 1 ? () => _go(_at + 1) : null),
          ]),
          const SizedBox(height: 8),
          FilledButton(key: const ValueKey('exam-hand-in'), onPressed: _handIn, child: const Text('Hand in')),
        ] else ...[
          Text('Your answer', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          Text.verbatim((_exam.answers[_id] ?? '').trim().isEmpty ? tr('(nothing written)') : _exam.answers[_id]!, key: const ValueKey('exam-given')),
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
        if (_harder.isNotEmpty)
          Text.verbatim(
            trCount(_harder.length, '{n} part of your study plans now counts as harder, so that the next plan gives it more time.', '{n} parts of your study plans now count as harder, so that the next plan gives them more time.'),
            key: const ValueKey('exam-harder'),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 16),
        for (final (i, id) in _exam.cardIds.indexed)
          ListTile(
            key: ValueKey('exam-result-$i'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(switch (_exam.marks[id]!) { Mark.right => Symbols.check_circle, Mark.partly => Symbols.contrast, Mark.wrong => Symbols.cancel }),
            title: Text.verbatim(_byId[id]?.card.faces.$1.replaceAll(RegExp(r'[*_`]'), '') ?? tr('This card was deleted.'), maxLines: 2, overflow: TextOverflow.ellipsis),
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
