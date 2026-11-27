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
import 'card_picture.dart';
import 'study_card.dart' show CardFaceText;

/// Asks how long a practice exam is, and starts one made of the cards of [noteIds] (the notes of a course): the weak and overdue
/// ones are the most likely. Nothing is started when there are no cards.
Future<void> startMockExam(
  BuildContext context, {
  required Course course,
  required String title,
  required List<String> noteIds,
  required CardRepository cards,
  required MockExamRepository exams,
  required CourseRepository courses,
  DateTime Function()? clock,
}) async {
  final now = (clock ?? DateTime.now)();
  final all = [for (final id in noteIds) ...await cards.all(source: id)];
  if (!context.mounted) return;
  if (all.length < 2) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('A practice exam needs at least two cards from the notes of this course.'))));
    return;
  }
  var count = [5, 10, 20, 30].lastWhere((n) => n <= all.length, orElse: () => all.length);
  var minutes = count * 2;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Practice exam'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Questions are cards of this course, the ones you know least first. You answer with no help and a clock running, then mark yourself against the cards.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          Text.verbatim(tr('Questions: {n}', {'n': count})),
          Slider.adaptive(
            key: const ValueKey('exam-count'),
            value: count.toDouble(),
            min: 2,
            max: all.length.clamp(2, 50).toDouble(),
            divisions: (all.length.clamp(2, 50) - 2).clamp(1, 48),
            onChanged: (v) => setState(() {
              count = v.round();
              minutes = count * 2;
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
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('exam-start'), onPressed: () => Navigator.pop(context, true), child: const Text('Start')),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;
  final picked = pickQuestions(all, count, now: now);
  final exam = MockExam(
    id: now.microsecondsSinceEpoch.toRadixString(36),
    courseId: course.folderId,
    title: title,
    minutes: minutes,
    cardIds: [for (final c in picked) c.id],
    startedAt: now,
  );
  await exams.save(exam);
  if (!context.mounted) return;
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, clock: clock)));
}

/// A practice exam: first the questions with the clock, then marking each answer against its card, then the result. The cards you got
/// wrong come back in the review (again), the ones half right as hard; the score is kept with the course as a practice result.
class MockExamScreen extends StatefulWidget {
  final MockExam exam;
  final CardRepository cards;
  final MockExamRepository exams;
  final CourseRepository courses;
  final DateTime Function()? clock;

  const MockExamScreen({super.key, required this.exam, required this.cards, required this.exams, required this.courses, this.clock});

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
                padding: const EdgeInsets.only(right: 16),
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
