import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../ai/ai_prompt.dart';
import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../ai/text_provider.dart';
import '../graph/graph_model.dart';
import '../graph/graph_service.dart';
import '../graph/study.dart';
import '../review/mastery_repository.dart';
import '../review/study_practice.dart';
import '../ai/spaced_repetition.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'review_view.dart';

/// The facts of the kept graphs (those made of facts), for the quizzes of study sessions. They are read again only when a graph changed.
class GraphStudyFacts implements StudyFactSource {
  final GraphService service;

  /// Where a quiz keeps what it showed: the cards of questions got wrong, and the evidence of what is known (either may be null: the quiz
  /// then writes nothing of that kind).
  final CardRepository? cards;
  final MasteryRepository? mastery;
  ({int stamp, List<FactSpot> facts})? _kept;

  GraphStudyFacts(this.service, {this.cards, this.mastery});

  /// (a model that is set up is enough to plan a quiz: it may be downloaded or loaded by the time the quiz is opened, and the quiz says
  /// so when it is not)
  @override
  bool get canQuiz => service.enabled() && service.ai?.provider != null && service.ai!.provider!.state != ProviderState.unavailable;

  @override
  Future<List<FactSpot>> facts() async {
    await service.refresh();
    final graphs = [for (final g in service.graphs) if (g.mode == 'facts') g];
    final stamp = Object.hashAll([for (final g in graphs) (g.id, g.updatedAt, service.editRevision(g.uid))]); // (only within this run)
    final kept = _kept;
    if (kept != null && kept.stamp == stamp) return kept.facts;
    final out = <FactSpot>[];
    for (final g in graphs) {
      final graph = await service.load(g.id);
      if (graph == null) continue;
      for (final n in graph.nodes) {
        if (n.kind == GraphNodeKind.fact && n.detail.isNotEmpty && n.noteId != null) out.add((noteId: n.noteId!, page: n.page, fact: StudyFact(n.label, n.detail, noteId: n.noteId, page: n.page)));
      }
    }
    _kept = (stamp: stamp, facts: out);
    return out;
  }

  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery}) =>
      showGraphStudy(context, service: service, title: title, facts: facts, tool: StudyTool.quiz, cards: cards ?? this.cards, mastery: mastery ?? this.mastery);
}

/// What a graded quiz answer leaves behind: a row of evidence at the place of the fact the question was made from (the score as a share of
/// 10), and, for an answer that was not correct, the question as a card of that fact's note (page kept) that is answered "again" once, as a
/// practice exam does for a wrong answer. Nothing is kept for a question whose fact has no note; either of [cards] and [mastery] may be null.
Future<void> recordQuizAnswer(QuizQuestion q, Grade g, {CardRepository? cards, MasteryRepository? mastery, DateTime? now}) async {
  final fact = q.fact, noteId = fact?.noteId;
  if (fact == null || noteId == null || noteId.isEmpty) return;
  final at = now ?? DateTime.now();
  await mastery?.add(MasteryEntry.now(noteId, g.score / 10, page: fact.page, kind: MasteryEntry.quiz, ref: q.question.length > 80 ? q.question.substring(0, 80) : q.question, at: at));
  if (g.correct || cards == null) return;
  final card = Flashcard(q.question, q.expected, page: fact.page);
  await cards.addAll(noteId, [card], now: at);
  final id = CardRepository.idOf(noteId, card.identity);
  final made = (await cards.all(source: noteId)).where((c) => c.id == id).firstOrNull;
  if (made != null) await cards.review(made, Recall.again, now: at);
}

/// Keeps the cards of [made] with the notes their facts are from (those whose fact has no note go to the deck of the graph). The answer is
/// the ids of all of them, those that were there before too.
Future<Set<String>> keepCitedCards(CardRepository cards, List<CitedCard> made) async {
  final bySource = <String, List<Flashcard>>{};
  for (final c in made) {
    bySource.putIfAbsent(c.fact?.noteId ?? CardRepository.graphSource, () => []).add(c.card);
  }
  final ids = <String>{};
  for (final e in bySource.entries) {
    await cards.addAll(e.key, e.value);
    for (final c in e.value) {
      ids.add(CardRepository.idOf(e.key, c.identity));
    }
  }
  return ids;
}

/// The facts of a topic (or of all of the graph when [cluster] is null), as the study tools read them, each with its note and page.
List<StudyFact> graphStudyFacts(KnowledgeGraph g, int? cluster) => [
  for (final n in g.nodes)
    if (n.kind == GraphNodeKind.fact && n.detail.isNotEmpty && (cluster == null || n.cluster == cluster)) StudyFact(n.label, n.detail, noteId: n.noteId, page: n.page),
];

/// Which study tool opens first.
enum StudyTool { cards, quiz }

/// The study tools for the facts of a topic (or of the whole graph): flashcards and a quiz that grades the answers. (Questions about
/// a topic go to the assistant, which answers from the notes themselves.)
Future<void> showGraphStudy(BuildContext context, {required GraphService service, required String title, required List<StudyFact> facts, StudyTool tool = StudyTool.cards, CardRepository? cards, MasteryRepository? mastery}) =>
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
          child: GraphStudy(service: service, title: title, facts: facts, initial: tool, cards: cards, mastery: mastery),
        ),
      ),
    );

class GraphStudy extends StatelessWidget {
  final GraphService service;
  final String title;
  final List<StudyFact> facts;
  final StudyTool initial;
  final CardRepository? cards;
  final MasteryRepository? mastery;

  const GraphStudy({super.key, required this.service, required this.title, required this.facts, this.initial = StudyTool.cards, this.cards, this.mastery});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // (cards are kept for review: without a place to keep them there is no Flashcards tab)
    final withCards = cards != null;
    return DefaultTabController(
      length: withCards ? 2 : 1,
      initialIndex: withCards ? initial.index : 0,
      child: Column(children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 8, 0),
          child: Row(children: [
            Expanded(
              child: Text.verbatim(tr('Study: {topic}', {'topic': title}), style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            Text.verbatim(trCount(facts.length, '{n} fact', '{n} facts'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
            IconButton(tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: () => Navigator.pop(context)),
          ]),
        ),
        TabBar(tabs: [if (withCards) Tab(text: tr('Flashcards')), Tab(text: tr('Quiz'))]),
        Expanded(
          child: facts.isEmpty
              ? Center(child: Text('There are no facts here to study.'))
              : !service.canStudy
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text.verbatim(tr('Studying needs an AI model: set one up in the Settings (on this device, or a service).'))))
                  : TabBarView(physics: const NeverScrollableScrollPhysics(), children: [
                      if (withCards) _CardsTab(service: service, facts: facts, cards: cards!),
                      _QuizTab(service: service, facts: facts, cards: cards, mastery: mastery),
                    ]),
        ),
      ]),
    );
  }
}

/// What the AI wrote, for the facts in batches: the answers of each batch, in order, without a card twice, each with the fact it cites.
Future<List<CitedCard>> _writeCards(GraphService service, List<StudyFact> facts, int count, AiPrompt Function(List<StudyFact>, int) prompt, AiCancel cancel) async {
  final out = <CitedCard>[];
  final batches = <List<StudyFact>>[for (var i = 0; i < facts.length; i += studyBatch) facts.sublist(i, i + studyBatch > facts.length ? facts.length : i + studyBatch)];
  final per = (count / batches.length).ceil().clamp(1, 12);
  for (final b in batches) {
    if (cancel.cancelled || out.length >= count) break;
    final answer = await service.studyComplete(prompt(b, per), maxTokens: 140 * per + 150, cancel: cancel);
    for (final c in parseCitedCards(answer, b)) {
      if (!out.any((o) => o.card.front == c.card.front)) out.add(c);
    }
  }
  return out.take(count).toList();
}

class _CardsTab extends StatefulWidget {
  final GraphService service;
  final List<StudyFact> facts;
  final CardRepository cards;
  const _CardsTab({required this.service, required this.facts, required this.cards});

  @override
  State<_CardsTab> createState() => _CardsTabState();
}

class _CardsTabState extends State<_CardsTab> with AutomaticKeepAliveClientMixin {
  bool _busy = false;
  String? _error;
  int _count = 10;
  AiCancel? _cancel;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _make() async {
    final cancel = _cancel = AiCancel();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final made = await _writeCards(widget.service, widget.facts, _count, cardsFromFactsPrompt, cancel);
      if (!mounted || cancel.cancelled) return;
      if (made.isEmpty) {
        setState(() {
          _busy = false;
          _error = tr('The AI did not write any usable cards. Try again.');
        });
        return;
      }
      final ids = await keepCitedCards(widget.cards, made);
      if (!mounted || cancel.cancelled) return;
      setState(() => _busy = false);
      // (the cards are with their notes now: they are gone through in the review, and the dialog is done)
      final navigator = Navigator.of(context);
      navigator.pop();
      await navigator.push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards, cardIds: ids)));
    } catch (e) {
      if (mounted && !cancel.cancelled) {
        setState(() {
          _busy = false;
          _error = '$e'.replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    if (_busy) {
      return _Working(onStop: () {
        _cancel?.cancel();
        setState(() => _busy = false);
      });
    }
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('The AI writes cards from the facts: a short question on the front, the answer from the facts on the back. The cards are kept with the notes they come from, and you go through them right away.', style: TextStyle(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 14),
      Wrap(spacing: 8, children: [
        for (final n in const [5, 10, 15, 20]) ChoiceChip(key: ValueKey('study-count-$n'), label: Text.verbatim('$n'), selected: _count == n, onSelected: (_) => setState(() => _count = n)),
      ]),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text.verbatim(_error!, key: const ValueKey('study-error'), style: TextStyle(color: scheme.error))),
      const SizedBox(height: 14),
      Align(alignment: AlignmentDirectional.centerStart, child: FilledButton.icon(key: const ValueKey('study-cards-make'), onPressed: _make, icon: const Icon(Symbols.auto_awesome, size: 18), label: const Text('Make flashcards'))),
    ]);
  }
}

class _Working extends StatelessWidget {
  final VoidCallback onStop;
  const _Working({required this.onStop});

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator.adaptive(),
          const SizedBox(height: 14),
          Text('The AI is writing...', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          OutlinedButton(key: const ValueKey('study-stop'), onPressed: onStop, child: const Text('Stop')),
        ]),
      );
}

class _QuizTab extends StatefulWidget {
  final GraphService service;
  final List<StudyFact> facts;
  final CardRepository? cards;
  final MasteryRepository? mastery;
  const _QuizTab({required this.service, required this.facts, this.cards, this.mastery});

  @override
  State<_QuizTab> createState() => _QuizTabState();
}

class _QuizTabState extends State<_QuizTab> with AutomaticKeepAliveClientMixin {
  QuizSession? _quiz;
  bool _busy = false;
  String? _error;
  // (a quiz of a few facts, a step of a study plan, asks as many questions as it has facts)
  late int _count = widget.facts.length <= 5 ? 5 : 8;
  AiCancel? _cancel;
  final _answer = TextEditingController();
  Grade? _grade;
  bool _grading = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _cancel?.cancel();
    _answer.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final cancel = _cancel = AiCancel();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final made = await _writeCards(widget.service, widget.facts, _count, quizPrompt, cancel);
      if (!mounted || cancel.cancelled) return;
      setState(() {
        _busy = false;
        if (made.isEmpty) {
          _error = tr('The AI did not write any usable questions. Try again.');
        } else {
          _quiz = QuizSession.cited(made);
          _grade = null;
        }
      });
    } catch (e) {
      if (mounted && !cancel.cancelled) {
        setState(() {
          _busy = false;
          _error = '$e'.replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  Future<void> _submit() async {
    final quiz = _quiz, q = quiz?.current;
    if (quiz == null || q == null || _answer.text.trim().isEmpty) return;
    setState(() {
      _grading = true;
      _error = null;
    });
    try {
      Grade? g;
      for (var i = 0; i < 2 && g == null; i++) {
        g = parseGrade(await widget.service.studyComplete(gradePrompt(q.question, q.expected, _answer.text.trim()), maxTokens: 300));
      }
      if (!mounted) return;
      if (g == null) {
        setState(() {
          _grading = false;
          _error = tr('The AI did not give a grade. Try sending the answer again.');
        });
        return;
      }
      quiz.record(q, g);
      try {
        await recordQuizAnswer(q, g, cards: widget.cards, mastery: widget.mastery);
      } catch (err) {
        debugPrint('keeping what a quiz answer showed failed: $err'); // (the quiz goes on without it)
      }
      if (!mounted) return;
      setState(() {
        _grading = false;
        _grade = g;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _grading = false;
          _error = '$e'.replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  void _next() {
    _quiz!.advance();
    _answer.clear();
    setState(() => _grade = null);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    if (_busy) {
      return _Working(onStop: () {
        _cancel?.cancel();
        setState(() => _busy = false);
      });
    }
    final quiz = _quiz;
    if (quiz == null) {
      return ListView(padding: const EdgeInsets.all(20), children: [
        Text('The AI writes questions about the facts. You answer in your own words, the AI grades the answer, and questions you know less well come back first.', style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 14),
        Wrap(spacing: 8, children: [
          for (final n in const [5, 8, 12]) ChoiceChip(key: ValueKey('quiz-count-$n'), label: Text.verbatim('$n'), selected: _count == n, onSelected: (_) => setState(() => _count = n)),
        ]),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text.verbatim(_error!, key: const ValueKey('study-error'), style: TextStyle(color: scheme.error))),
        const SizedBox(height: 14),
        Align(alignment: AlignmentDirectional.centerStart, child: FilledButton.icon(key: const ValueKey('quiz-make'), onPressed: _make, icon: const Icon(Symbols.quiz, size: 18), label: const Text('Make a quiz'))),
      ]);
    }
    final q = quiz.current;
    final g = _grade;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Row(children: [
        Expanded(child: LinearProgressIndicator(value: quiz.overall, key: const ValueKey('quiz-progress'))),
        const SizedBox(width: 12),
        Text.verbatim(tr('{done} of {total} mastered', {'done': quiz.masteredCount, 'total': quiz.questions.length}), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      ]),
      const SizedBox(height: 16),
      if (q == null || (quiz.done && g == null)) ...[
        Icon(Symbols.emoji_events, size: 28, color: scheme.onSurfaceVariant),
        const SizedBox(height: 8),
        Text('You have mastered every question.', key: const ValueKey('quiz-done')),
      ] else ...[
        Text.verbatim(q.question, key: const ValueKey('quiz-question'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('quiz-answer'),
          controller: _answer,
          enabled: g == null && !_grading,
          minLines: 2,
          maxLines: 6,
          decoration: InputDecoration(border: const OutlineInputBorder(), hintText: tr('Your answer')),
        ),
        const SizedBox(height: 10),
        if (g == null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(key: const ValueKey('quiz-send'), onPressed: _grading ? null : _submit, child: _grading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(strokeWidth: 2,)) : const Text('Check my answer')),
          )
        else ...[
          Row(children: [
            Icon(g.correct ? Symbols.check_circle : Symbols.cancel, color: g.correct ? Colors.green : scheme.error),
            const SizedBox(width: 8),
            Text.verbatim(tr('Score {n} of 10', {'n': g.score}), key: const ValueKey('quiz-score'), style: Theme.of(context).textTheme.titleSmall),
          ]),
          if (g.feedback.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text.verbatim(g.feedback, key: const ValueKey('quiz-feedback'))),
          const SizedBox(height: 8),
          Text.verbatim('${tr('Expected answer')}: ${q.expected}', key: const ValueKey('quiz-expected'), style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          Align(alignment: AlignmentDirectional.centerStart, child: FilledButton(key: const ValueKey('quiz-next'), onPressed: _next, child: const Text('Next question'))),
        ],
      ],
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text.verbatim(_error!, key: const ValueKey('study-error'), style: TextStyle(color: scheme.error))),
      const SizedBox(height: 14),
      TextButton.icon(onPressed: () => setState(() => _quiz = null), icon: const Icon(Symbols.refresh, size: 18), label: const Text('Make a new quiz')),
    ]);
  }
}
