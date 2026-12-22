import '../util/user_message.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/card_repository.dart';
import '../graph/study.dart' as study;
import '../data/settings_repository.dart';
import '../ink/pad_reading.dart';
import '../ink/pad_strokes.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/mastery_repository.dart';
import '../review/quiz.dart';
import 'graph_study.dart' show recordQuizAnswer;
import 'quiz_editor.dart';
import 'written_answer.dart';

/// Marks a written answer with a model: the score, whether it is right and what was missing; null: the model said no score.
typedef QuizMarker = Future<study.Grade?> Function(String question, String expected, String answer);

enum _Phase { start, asking, marking, done }

/// Takes a saved quiz: one question at a time, with the answer shown after each or only at the end, then the score. It also lists how it
/// went before. Without a model written answers are marked by the person.
class QuizRunnerScreen extends StatefulWidget {
  final QuizRepository quizzes;
  final String quizId;

  /// Where wrong answers become cards and what was shown is kept (either may be null: nothing of that kind is written).
  final CardRepository? cards;
  final MasteryRepository? mastery;

  /// The notes that are there (id -> title): only a question about one of them leaves evidence or a card.
  final Map<String, String> noteTitles;

  /// Null: no model.
  final QuizMarker? marker;
  final DateTime Function()? clock;

  /// A quiz that is only taken (of a locked note): nothing of it or of how it went is kept. [quizId] is not looked up then.
  final SavedQuiz? unsaved;

  /// Starts asking at once, without the start page (all questions that can be asked, answers shown after each); [onFinished] is called when
  /// the last one was answered (and how it went was kept). Without either the quiz behaves as it always did.
  final bool startAtOnce;
  final VoidCallback? onFinished;

  /// What reads answers written on the pad; null: the readers of the app.
  final PadReader? reader;

  /// The ids of the questions whose wrong answers make no card although [Quiz.wrongToCards] of the quiz shown says so (questions taken
  /// together from several quizzes).
  final Set<String> noCards;

  const QuizRunnerScreen(
      {super.key, required this.quizzes, required this.quizId, this.cards, this.mastery, this.noteTitles = const {}, this.marker, this.clock, this.unsaved, this.startAtOnce = false, this.onFinished, this.reader, this.noCards = const {}});

  @override
  State<QuizRunnerScreen> createState() => _QuizRunnerScreenState();
}

class _QuizRunnerScreenState extends State<QuizRunnerScreen> {
  SavedQuiz? _quiz;
  bool _gone = false;
  var _atEnd = false;
  var _began = false;
  var _phase = _Phase.start;

  /// The questions of this run, in order.
  List<QuizItem> _run = const [];
  int _at = 0;
  final _answers = <String, QuizAnswer>{};

  /// The written answers that are still to be marked (answers shown at the end only).
  final _pending = <QuizItem>[];
  final _typed = <String, String>{};

  // ---- what belongs to the question in front
  final _chosen = <int>{};
  final _fields = <TextEditingController>[];
  bool _revealed = false;
  bool _busy = false;
  study.Grade? _grade;
  String? _error;

  // ---- answers written by hand
  /// Whether answers are written on a pad rather than typed.
  var _write = false;

  /// The pads by question id (one for a written answer, one for each gap), the questions whose answer was given on them and waits to be
  /// marked, and the pictures of the marked ones.
  final _pads = <String, List<PadAnswer>>{};
  final _wrote = <String>{};
  final _shots = <String, PadPicture>{};
  late final PadReader _reader = widget.reader ?? padReaderOf(context);
  late final SettingsRepository _settings = SettingsRepository(widget.quizzes.store.database);

  /// Whether [q] is (or was) answered on a pad.
  bool _writing(QuizItem q) => (q.type == QuizType.free || q.type == QuizType.cloze) && (_phase == _Phase.marking ? _wrote.contains(q.id) : _write);

  List<PadAnswer> _padsOf(QuizItem q) => _pads.putIfAbsent(q.id, () => [for (var i = 0; i < (q.type == QuizType.cloze ? clozeBlanks(q.prompt).length : 1); i++) PadAnswer(_reader)]);

  void _dropPads() {
    final old = [for (final list in _pads.values) ...list];
    _pads.clear();
    _wrote.clear();
    _shots.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final p in old) {
        p.dispose();
      }
    });
  }

  /// The answer of [q] as the person sees it: typed, or read of the writing.
  String _given(QuizItem q) => _writing(q) ? textOfAnswers(_padsOf(q)) : _fields.first.text.trim();

  /// [build] with whether the writing of [q] is still being read, again whenever that changes.
  Widget _whenRead(QuizItem q, Widget Function(List<PadAnswer> pads, bool reading) build) {
    if (!_writing(q)) return build(const [], false);
    final pads = _padsOf(q);
    return ListenableBuilder(listenable: Listenable.merge(pads), builder: (context, _) => build(pads, pads.any((p) => p.busy)));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    for (final p in _pads.values.expand((l) => l)) {
      p.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final quiz = widget.unsaved ?? await widget.quizzes.load(widget.quizId);
    if (mounted) {
      setState(() {
        _quiz = quiz;
        _gone = quiz == null;
      });
      if (widget.startAtOnce && quiz != null && _phase == _Phase.start && !_began && _askable.isNotEmpty) {
        _began = true;
        _start(_askable);
      }
    }
  }

  List<QuizItem> get _askable => [for (final q in _quiz!.questions) if (askable(q)) q];

  /// The questions of the last attempt that were wrong and are still there.
  List<QuizItem> get _lastWrong {
    final wrong = _quiz!.attempts.firstOrNull?.wrongIds ?? const <String>{};
    return [for (final q in _askable) if (wrong.contains(q.id)) q];
  }

  void _start(List<QuizItem> questions) {
    _run = questions;
    _at = 0;
    _answers.clear();
    _pending.clear();
    _typed.clear();
    _dropPads();
    _phase = _Phase.asking;
    _open(_run.first);
  }

  /// Clears what belonged to the question before, and makes the fields [q] needs.
  void _open(QuizItem q) {
    final old = [..._fields];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final f in old) {
        f.dispose();
      }
    });
    _fields
      ..clear()
      ..addAll([
        for (var i = 0; i < (q.type == QuizType.cloze ? clozeBlanks(q.prompt).length : (q.type == QuizType.free ? 1 : 0)); i++) TextEditingController(text: _phase == _Phase.marking ? _typed[q.id] ?? '' : ''),
      ]);
    _chosen.clear();
    _revealed = _phase == _Phase.marking;
    _grade = null;
    _error = null;
    _busy = false;
    setState(() {});
  }

  QuizItem get _current => _phase == _Phase.marking ? _pending.first : _run[_at];

  /// Takes the mark of a question: kept for the attempt, and as evidence and a card where it names a note.
  Future<void> _mark(QuizItem q, bool right, {int? score, String answer = ''}) async {
    final shot = _writing(q) ? await pictureOfAnswers(context, _padsOf(q)) : null;
    if (shot != null) _shots[q.id] = shot;
    final a = QuizAnswer(questionId: q.id, correct: right, score: score, answer: answer, picture: shot == null || widget.unsaved != null ? null : CardRepository.pictureId(shot.png));
    _answers[q.id] = a;
    final noteId = q.noteId;
    if (noteId == null || !widget.noteTitles.containsKey(noteId)) return;
    final question = switch (q.type) {
      QuizType.cloze => clozeQuestion(q.prompt),
      QuizType.choice => '${q.prompt}\n\n${[for (final o in q.options) '- $o'].join('\n')}',
      QuizType.trueFalse => '${tr('True or false?')} ${q.prompt}',
      _ => q.prompt,
    };
    final expected = [_expected(q), q.explanation].where((s) => s.isNotEmpty).join('\n\n');
    try {
      await recordQuizAnswer(
        study.QuizQuestion(question, expected, fact: study.StudyFact('', expected, noteId: noteId, page: q.page)),
        study.Grade(a.score, right, ''),
        cards: _quiz!.quiz.wrongToCards && !widget.noCards.contains(q.id) ? widget.cards : null,
        mastery: widget.mastery,
        now: widget.clock?.call(),
        ink: shot,
      );
    } catch (e) {
      debugPrint('keeping what a quiz answer showed failed: $e'); // (the quiz goes on without it)
    }
  }

  String _expected(QuizItem q) => switch (q.type) {
        QuizType.choice => [for (final c in q.correct) if (c < q.options.length) q.options[c]].join(', '),
        QuizType.trueFalse => tr(q.isTrue ? 'True' : 'False'),
        QuizType.cloze => clozeSolution(q.prompt),
        _ => q.answer,
      };

  /// An answer that can be marked at once: shown, or (answers at the end) on to the next.
  Future<void> _answered(QuizItem q, bool right, String answer) async {
    if (_busy) return;
    setState(() => _busy = true);
    await _mark(q, right, answer: answer);
    if (!mounted) return;
    if (_atEnd) {
      await _advance();
    } else {
      setState(() {
        _busy = false;
        _revealed = true;
      });
    }
  }

  /// A written answer marked by the person or the model.
  Future<void> _marked(QuizItem q, bool right, {int? score}) async {
    if (_busy) return;
    setState(() => _busy = true);
    await _mark(q, right, score: score, answer: _given(q));
    if (!mounted) return;
    setState(() => _busy = false);
    if (_phase == _Phase.marking) await _advance();
  }

  Future<void> _askModel(QuizItem q) async {
    final answer = _given(q);
    if (answer.isEmpty) {
      final unread = _writing(q) && _padsOf(q).any((p) => p.ink.isNotEmpty);
      setState(() => _error = unread ? tr('Your writing could not be read. Type what it says, or mark yourself.') : tr('Write your answer first.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    study.Grade? grade;
    try {
      grade = await widget.marker!(q.prompt, q.answer, answer);
      if (grade == null) _error = tr('The AI did not give a grade. Try sending the answer again.');
    } catch (e) {
      _error = userMessage(e);
    }
    // (the person may have marked it, or moved on, while the model thought)
    if (!mounted || _current.id != q.id) return;
    if (grade != null) {
      await _mark(q, grade.correct, score: grade.score, answer: answer);
      if (!mounted) return;
    }
    setState(() {
      _busy = false;
      _revealed = _revealed || grade != null;
      _grade = grade;
    });
  }

  Future<void> _advance() async {
    if (_phase == _Phase.marking) {
      _pending.removeAt(0);
      if (_pending.isNotEmpty) return _open(_pending.first);
      return _finish();
    }
    if (_at + 1 < _run.length) {
      _at++;
      return _open(_run[_at]);
    }
    if (_pending.isNotEmpty) {
      _phase = _Phase.marking;
      return _open(_pending.first);
    }
    return _finish();
  }

  Future<void> _finish() async {
    setState(() {
      _phase = _Phase.done;
      _busy = false;
    });
    if (widget.unsaved == null) {
      for (final shot in _shots.values) {
        await CardRepository.putPictureIn(widget.quizzes.store.database, shot.png, width: shot.width, height: shot.height);
      }
    }
    if (widget.unsaved == null) await widget.quizzes.addAttempt(widget.quizId, QuizAttempt(at: widget.clock?.call() ?? DateTime.now(), answers: [for (final q in _run) ?_answers[q.id]]));
    await _load();
    if (mounted) widget.onFinished?.call();
  }

  @override
  Widget build(BuildContext context) {
    final quiz = _quiz;
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(quiz?.quiz.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: quiz == null
          ? Center(child: _gone ? const Text('This quiz is no longer there.') : const CircularProgressIndicator.adaptive())
          : switch (_phase) {
              _Phase.start => _startPage(context),
              _Phase.done => _donePage(context),
              _ => _questionPage(context, _current),
            },
    );
  }

  Widget _quiet(BuildContext context, String text, {Key? key}) => Text.verbatim(text, key: key, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant));

  Widget _startPage(BuildContext context) {
    final all = _askable, wrong = _lastWrong;
    final skipped = _quiz!.questions.length - all.length;
    return QuizPage(children: [
      Text.verbatim(trCount(all.length, '{n} question', '{n} questions'), style: Theme.of(context).textTheme.titleMedium),
      if (skipped > 0) _quiet(context, trCount(skipped, '{n} question cannot be asked: edit it to complete it.', '{n} questions cannot be asked: edit them to complete them.'), key: const ValueKey('quiz-skipped')),
      const SizedBox(height: 16),
      const Text('Show the answers'),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        ChoiceChip(key: const ValueKey('quiz-feedback-each'), label: const Text('After each question'), selected: !_atEnd, onSelected: (_) => setState(() => _atEnd = false)),
        ChoiceChip(key: const ValueKey('quiz-feedback-end'), label: const Text('At the end'), selected: _atEnd, onSelected: (_) => setState(() => _atEnd = true)),
      ]),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(key: const ValueKey('quiz-start'), onPressed: all.isEmpty ? null : () => _start(all), icon: const Icon(Symbols.play_arrow), label: const Text('Start')),
        if (wrong.isNotEmpty) OutlinedButton(key: const ValueKey('quiz-start-wrong'), onPressed: () => _start(wrong), child: Text.verbatim(tr('Only the ones I got wrong ({n})', {'n': wrong.length}))),
      ]),
      if (_quiz!.attempts.isNotEmpty) ...[
        Padding(padding: const EdgeInsets.only(top: 24, bottom: 4), child: Text('Earlier attempts', style: Theme.of(context).textTheme.titleSmall)),
        for (final a in _quiz!.attempts)
          ListTile(
            key: ValueKey('quiz-attempt-${a.id}'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text.verbatim(tr('{right} of {total} right', {'right': a.right, 'total': a.total})),
            subtitle: _quiet(context, '${MaterialLocalizations.of(context).formatMediumDate(a.at)} ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(a.at))}'),
          ),
      ],
    ]);
  }

  Widget _questionPage(BuildContext context, QuizItem q) {
    final scheme = Theme.of(context).colorScheme;
    final marking = _phase == _Phase.marking;
    final answer = _answers[q.id];
    final position = _quiet(context, marking ? tr('Mark your written answers ({n} left)', {'n': _pending.length}) : tr('Question {n} of {total}', {'n': _at + 1, 'total': _run.length}), key: const ValueKey('quiz-position'));
    return QuizPage(children: [
      if (!marking && (q.type == QuizType.free || q.type == QuizType.cloze))
        // (a Wrap: on a phone, and with large text, the switch goes under the line instead of squeezing it)
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          position,
          TypeWriteSwitch(write: _write, onChanged: _revealed || _busy ? null : (v) => setState(() {
                    _write = v;
                    _error = null;
                  })),
        ])
      else
        position,
      const SizedBox(height: 8),
      KeyedSubtree(key: ValueKey('quiz-prompt-${q.id}'), child: QuizText(q.type == QuizType.cloze ? clozeQuestion(q.prompt) : q.prompt)),
      const SizedBox(height: 16),
      ...switch (q.type!) {
        QuizType.choice => _choice(context, q),
        QuizType.trueFalse => _trueFalse(context, q),
        QuizType.cloze => _cloze(context, q),
        QuizType.free => _free(context, q),
      },
      if (_revealed && answer != null && q.type != QuizType.free) _verdict(context, answer.correct),
      if (_revealed && q.explanation.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: KeyedSubtree(key: const ValueKey('quiz-why'), child: QuizText(q.explanation, color: scheme.onSurfaceVariant))),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(_error!, key: const ValueKey('quiz-error'), style: TextStyle(color: scheme.error))),
      if (_revealed && answer != null && !marking)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton(key: const ValueKey('quiz-next'), onPressed: _advance, child: Text(_at + 1 >= _run.length && _pending.isEmpty ? 'Finish' : 'Next')),
          ),
        ),
    ]);
  }

  Widget _verdict(BuildContext context, bool right) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(children: [
        Icon(right ? Symbols.check_circle : Symbols.cancel, color: right ? scheme.primary : scheme.error),
        const SizedBox(width: 8),
        Expanded(child: Text(right ? 'Right' : 'Wrong', key: ValueKey(right ? 'quiz-right' : 'quiz-wrong'), style: Theme.of(context).textTheme.titleSmall)),
      ]),
    );
  }

  /// One thing that can be chosen; once the answer shows, the right ones and the wrong choices say so.
  Widget _option(BuildContext context, {required Key key, required Widget child, required bool chosen, required bool right, required bool several, VoidCallback? onTap}) {
    final scheme = Theme.of(context).colorScheme;
    final wrong = _revealed && chosen && !right;
    final icon = _revealed && right
        ? Symbols.check_circle
        : wrong
            ? Symbols.cancel
            : several
                ? (chosen ? Symbols.check_box : Symbols.check_box_outline_blank)
                : (chosen ? Symbols.radio_button_checked : Symbols.radio_button_unchecked);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        selected: chosen,
        child: Card(
          margin: EdgeInsets.zero,
          color: _revealed && right ? scheme.primaryContainer : (wrong ? scheme.errorContainer : null),
          child: InkWell(
            key: key,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(icon, size: 20),
                const SizedBox(width: 12),
                Expanded(child: IgnorePointer(child: child)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _choice(BuildContext context, QuizItem q) {
    final several = q.correct.toSet().length > 1;
    String chosenText(Set<int> c) => [for (final i in c.toList()..sort()) q.options[i]].join(', ');
    return [
      if (several) Padding(padding: const EdgeInsets.only(bottom: 8), child: _quiet(context, tr('Choose all that are right.'))),
      for (final (i, o) in q.options.indexed)
        _option(
          context,
          key: ValueKey('quiz-choice-$i'),
          child: QuizText(o),
          chosen: _chosen.contains(i),
          right: q.correct.contains(i),
          several: several,
          onTap: _revealed || _busy
              ? null
              : () {
                  if (several) {
                    setState(() => _chosen.contains(i) ? _chosen.remove(i) : _chosen.add(i));
                  } else {
                    _chosen.add(i);
                    _answered(q, choiceRight(q, _chosen), chosenText(_chosen));
                  }
                },
        ),
      if (several && !_revealed) _check(_chosen.isEmpty || _busy ? null : () => _answered(q, choiceRight(q, _chosen), chosenText(_chosen))),
    ];
  }

  List<Widget> _trueFalse(BuildContext context, QuizItem q) => [
        for (final (i, label) in [tr('True'), tr('False')].indexed)
          _option(
            context,
            key: ValueKey(i == 0 ? 'quiz-true' : 'quiz-false'),
            child: Text.verbatim(label),
            chosen: _chosen.contains(i),
            right: q.correct.contains(i),
            several: false,
            onTap: _revealed || _busy
                ? null
                : () {
                    _chosen.add(i);
                    _answered(q, choiceRight(q, _chosen), label);
                  },
          ),
      ];

  Widget _check(VoidCallback? onPressed) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Align(alignment: AlignmentDirectional.centerStart, child: FilledButton(key: const ValueKey('quiz-check'), onPressed: onPressed, child: const Text('Check'))),
      );

  /// On to the next question with this one still to be marked (answers shown at the end).
  void _later(QuizItem q) {
    if (_writing(q)) {
      _wrote.add(q.id);
    } else {
      _typed[q.id] = _fields.first.text.trim();
    }
    _pending.add(q);
    _advance();
  }

  Widget _next(QuizItem q) => Align(
        alignment: AlignmentDirectional.centerEnd,
        child: _whenRead(q, (pads, reading) => FilledButton(key: const ValueKey('quiz-next'), onPressed: reading ? null : () => _later(q), child: Text(reading ? 'Reading...' : (_at + 1 >= _run.length ? 'Finish' : 'Next')))),
      );

  Widget _show(QuizItem q) => _whenRead(q, (pads, reading) => FilledButton(key: const ValueKey('quiz-show'), onPressed: _busy || reading ? null : () => setState(() => _revealed = true), child: Text(reading ? 'Reading...' : 'Show answer')));

  Widget _selfMark(QuizItem q, {Widget? also}) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(key: const ValueKey('quiz-self-right'), onPressed: _busy ? null : () => _marked(q, true), icon: const Icon(Symbols.check, size: 18), label: const Text('I was right')),
          OutlinedButton.icon(key: const ValueKey('quiz-self-wrong'), onPressed: _busy ? null : () => _marked(q, false), icon: const Icon(Symbols.close, size: 18), label: const Text('I was wrong')),
          ?also,
        ]),
      );

  /// (after a model marked it in the marking at the end, the verdict is read first)
  Widget _nextMarking() => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Align(alignment: AlignmentDirectional.centerEnd, child: FilledButton(key: const ValueKey('quiz-next'), onPressed: _advance, child: Text(_pending.length <= 1 ? 'Finish' : 'Next'))),
      );

  Widget _pad(QuizItem q, PadAnswer pad, int i, {required bool small, required String label}) => WrittenAnswer(
        key: ValueKey('written-${q.id}-$i'),
        answer: pad,
        writable: !_revealed && !_busy,
        editable: !_revealed && !_busy,
        small: small,
        settings: _settings,
        label: label,
      );

  List<Widget> _cloze(BuildContext context, QuizItem q) {
    final writing = _writing(q), marking = _phase == _Phase.marking;
    void check() {
      if (writing) {
        final pads = _padsOf(q);
        if (pads.any((p) => p.unread)) return; // (nothing that was not read is marked)
        final said = [for (final p in pads) p.text.trim()];
        _answered(q, clozeRight(q.prompt, said), said.join(', '));
        return;
      }
      final typed = [for (final f in _fields) f.text];
      _answered(q, clozeRight(q.prompt, typed), typed.join(', '));
    }

    final gaps = _fields.length;
    return [
      if (writing)
        for (final (i, pad) in _padsOf(q).indexed) ...[
          if (gaps > 1) Padding(padding: const EdgeInsets.only(bottom: 4), child: _quiet(context, tr('Blank {n}', {'n': i + 1}))),
          Padding(padding: const EdgeInsets.only(bottom: 8), child: _pad(q, pad, i, small: true, label: tr('Writing pad for blank {n}', {'n': i + 1}))),
        ]
      else
        for (final (i, f) in _fields.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              key: ValueKey('quiz-blank-$i'),
              controller: f,
              enabled: !_revealed && !_busy,
              decoration: InputDecoration(labelText: gaps > 1 ? tr('Blank {n}', {'n': i + 1}) : tr('Your answer'), border: const OutlineInputBorder()),
              onSubmitted: (_) {
                if (i == gaps - 1) check();
              },
            ),
          ),
      if (!_revealed && !writing) _check(_busy ? null : check),
      if (!_revealed && writing)
        _whenRead(q, (pads, reading) {
          final unread = pads.any((p) => p.unread);
          // (without a reader, or where it could not read, the person compares and marks)
          final self = !_reader.canRead || pads.any((p) => p.failed);
          if (!_reader.canRead) return _atEnd ? _next(q) : Align(alignment: AlignmentDirectional.centerStart, child: _show(q));
          return Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(key: const ValueKey('quiz-check'), onPressed: _busy || unread ? null : check, child: Text(reading ? 'Reading...' : 'Check')),
            if (self) _atEnd ? _next(q) : _show(q),
          ]);
        }),
      if (_revealed) Padding(padding: const EdgeInsets.only(top: 8), child: KeyedSubtree(key: const ValueKey('quiz-solution'), child: QuizText(clozeSolution(q.prompt)))),
      if (_revealed && writing && _answers[q.id] == null) _selfMark(q),
      if (marking && _answers[q.id] != null) _nextMarking(),
    ];
  }

  List<Widget> _free(BuildContext context, QuizItem q) {
    final marking = _phase == _Phase.marking;
    final answer = _answers[q.id];
    final scheme = Theme.of(context).colorScheme;
    final writing = _writing(q);
    final model = widget.marker == null || (writing && !_reader.canRead)
        ? null
        : _whenRead(
            q,
            (pads, reading) => OutlinedButton.icon(
              key: const ValueKey('quiz-ai'),
              onPressed: _busy || reading ? null : () => _askModel(q),
              icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)) : const Icon(Symbols.auto_awesome, size: 18),
              label: const Text('Check with AI'),
            ),
          );
    return [
      if (writing)
        _pad(q, _padsOf(q).first, 0, small: false, label: tr('Writing pad: write your answer with a pen or a finger'))
      else
        TextField(
          key: const ValueKey('quiz-answer'),
          controller: _fields.first,
          enabled: !_revealed && !_busy,
          minLines: 2,
          maxLines: 8,
          decoration: InputDecoration(hintText: tr('Your answer'), border: const OutlineInputBorder()),
        ),
      const SizedBox(height: 8),
      if (!_revealed && _atEnd)
        _next(q)
      else if (!_revealed)
        Wrap(spacing: 8, runSpacing: 8, children: [_show(q), ?model])
      else ...[
        Text('Expected answer', style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
        KeyedSubtree(key: const ValueKey('quiz-expected'), child: QuizText(q.answer)),
        if (_grade != null) ...[
          const SizedBox(height: 8),
          Text.verbatim(tr('Score {n} of 10', {'n': _grade!.score}), key: const ValueKey('quiz-grade'), style: Theme.of(context).textTheme.titleSmall),
          if (_grade!.feedback.isNotEmpty) Text.verbatim(_grade!.feedback),
        ],
        if (answer != null) _verdict(context, answer.correct) else _selfMark(q, also: model),
        if (marking && answer != null) _nextMarking(),
      ],
    ];
  }

  Widget _donePage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final right = _answers.values.where((a) => a.correct).length;
    final wrong = [for (final q in _run) if (_answers[q.id]?.correct == false) q];
    return QuizPage(children: [
      Text.verbatim(tr('{right} of {total} right', {'right': right, 'total': _run.length}), key: const ValueKey('quiz-score'), style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton(key: const ValueKey('quiz-again'), onPressed: () => _start(_askable), child: const Text('Take it again')),
        if (wrong.isNotEmpty) OutlinedButton(key: const ValueKey('quiz-again-wrong'), onPressed: () => _start(wrong), child: Text.verbatim(tr('Only the ones I got wrong ({n})', {'n': wrong.length}))),
        TextButton(key: const ValueKey('quiz-to-start'), onPressed: () => setState(() => _phase = _Phase.start), child: const Text('Back to the quiz')),
      ]),
      const SizedBox(height: 16),
      for (final q in _run)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(_answers[q.id]?.correct == true ? Symbols.check_circle : Symbols.cancel, size: 20, color: _answers[q.id]?.correct == true ? scheme.primary : scheme.error),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                QuizText(q.type == QuizType.cloze ? clozeQuestion(q.prompt) : q.prompt),
                QuizText(_expected(q), color: scheme.onSurfaceVariant),
              ]),
            ),
          ]),
        ),
    ]);
  }
}
