import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../ink/pad_strokes.dart' show PadPicture;
import '../ai/text_provider.dart';
import '../graph/graph_model.dart';
import '../graph/graph_service.dart';
import '../graph/study.dart';
import '../review/mastery_repository.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart';
import '../review/step_questions.dart';
import '../review/study_practice.dart';
import '../ai/spaced_repetition.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'quiz_launch.dart';
import 'review_view.dart';

/// The facts of the kept graphs (those made of facts), for the quizzes of study sessions. They are read again only when a graph changed.
class GraphStudyFacts implements StudyFactSource, StudyQuestions {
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
  QuestionSource? get questions => QuestionSource(
      quizzes: QuizRepository(service.edits.learning),
      notes: service.notes,
      model: () => service.canStudy ? service.studyComplete : null,
      noteTitles: service.noteTitles,
      mastery: mastery,
      budget: service.ai?.contextChars ?? 6000,
      parallel: service.studyParallel);

  @override
  Future<bool> kept(String key) async => await QuizRepository(service.edits.learning).findByKey(key) != null;

  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key}) async {
    var id = key == null ? null : await QuizRepository(service.edits.learning).findByKey(key);
    if (!context.mounted) return;
    if (id == null) {
      if (!service.canStudy) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Studying needs an AI model: set one up in the Settings (on this device, or a service).'))));
        return;
      }
      id = await makeQuiz(context, service, title, facts, count: facts.length <= 5 ? 5 : 8, origin: Quiz.plan, key: key);
    }
    if (id == null || !context.mounted) return;
    await _runQuiz(Navigator.of(context), service, id, cards: cards ?? this.cards, mastery: mastery ?? this.mastery);
  }
}

/// What a graded quiz answer leaves behind: a row of evidence at the place of the fact the question was made from (the score as a share of
/// 10), and, for an answer that was not correct, the question as a card of that fact's note (page kept) that is answered "again" once, as a
/// practice exam does for a wrong answer. Nothing is kept for a question whose fact has no note; either of [cards] and [mastery] may be null.
///
/// [ink] is the picture of an answer written by hand: the card of a wrong one shows it.
Future<void> recordQuizAnswer(QuizQuestion q, Grade g, {CardRepository? cards, MasteryRepository? mastery, DateTime? now, PadPicture? ink}) async {
  final fact = q.fact, noteId = fact?.noteId;
  if (fact == null || noteId == null || noteId.isEmpty) return;
  final at = now ?? DateTime.now();
  await mastery?.add(MasteryEntry.now(noteId, g.score / 10, page: fact.page, kind: MasteryEntry.quiz, ref: q.question.length > 80 ? q.question.substring(0, 80) : q.question, at: at));
  if (g.correct || cards == null) return;
  final card = Flashcard(q.question, q.expected, page: fact.page);
  await cards.addAll(noteId, [card], now: at);
  final id = CardRepository.idOf(noteId, card.identity);
  final made = (await cards.all(source: noteId)).where((c) => c.id == id).firstOrNull;
  if (made == null) return;
  await cards.review(made, Recall.again, now: at);
  if (ink != null) await cards.setInkPicture(id, await cards.putPicture(ink.png, width: ink.width, height: ink.height));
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
                      _QuizTab(service: service, title: title, facts: facts, cards: cards, mastery: mastery),
                    ]),
        ),
      ]),
    );
  }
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
      final made = await writeCited(widget.service.studyComplete, widget.facts, _count, cardsFromFactsPrompt, cancel, budget: widget.service.ai?.contextChars ?? 6000, parallel: widget.service.studyParallel);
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
          _error = userMessage(e);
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

/// Makes a quiz of the facts: written answers, which the runner can have the model check. It is kept as a saved quiz and opened.
class _QuizTab extends StatefulWidget {
  final GraphService service;
  final String title;
  final List<StudyFact> facts;
  final CardRepository? cards;
  final MasteryRepository? mastery;
  const _QuizTab({required this.service, required this.title, required this.facts, this.cards, this.mastery});

  @override
  State<_QuizTab> createState() => _QuizTabState();
}

class _QuizTabState extends State<_QuizTab> with AutomaticKeepAliveClientMixin {
  // (a quiz of a few facts asks as many questions as it has facts)
  late int _count = widget.facts.length <= 5 ? 5 : 8;

  @override
  bool get wantKeepAlive => true;

  Future<void> _make() async {
    final navigator = Navigator.of(context);
    final made = await makeQuiz(context, widget.service, widget.title, widget.facts, count: _count, origin: Quiz.graph);
    if (made == null || !mounted) return;
    // (the dialog is done: the quiz is in the hub now)
    if (ModalRoute.of(context) is PopupRoute) navigator.pop();
    await _runQuiz(navigator, widget.service, made, cards: widget.cards, mastery: widget.mastery);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('The AI writes questions about the facts. You answer in your own words and can have the AI check each answer. The quiz is kept in the Learning hub.', style: TextStyle(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 14),
      Wrap(spacing: 8, children: [
        for (final n in const [5, 8, 12]) ChoiceChip(key: ValueKey('quiz-count-$n'), label: Text.verbatim('$n'), selected: _count == n, onSelected: (_) => setState(() => _count = n)),
      ]),
      const SizedBox(height: 14),
      Align(alignment: AlignmentDirectional.centerStart, child: FilledButton.icon(key: const ValueKey('quiz-make'), onPressed: _make, icon: const Icon(Symbols.quiz, size: 18), label: const Text('Make a quiz'))),
    ]);
  }
}

/// Writes [count] written-answer questions about [facts] behind a dialog and keeps them as a quiz; the answer is its id (null: stopped, or
/// nothing could be made, which was said). Facts of locked notes are left out.
Future<String?> makeQuiz(BuildContext context, GraphService service, String title, List<StudyFact> facts, {required int count, required String origin, String? key}) =>
    runQuizWork<String>(context, (cancel) async {
      final open = await unlockedFacts(service.notes, facts);
      if (open.isEmpty) throw StateError(tr('A quiz is not made of a locked note: it would be kept unencrypted.'));
      final questions = await generateQuestions(service.studyComplete, open, count, const {QuizType.free}, cancel, budget: service.ai?.contextChars ?? 6000, parallel: service.studyParallel);
      if (cancel.cancelled) throw StateError(tr('(stopped)'));
      if (questions.isEmpty) throw StateError(tr('The AI did not write any usable questions. Try again.'));
      return QuizRepository(service.edits.learning).create(name: title, origin: origin, key: key, questions: questions);
    });

/// Opens the saved quiz [quizId] with the model of [service] to check written answers.
Future<void> _runQuiz(NavigatorState navigator, GraphService service, String quizId, {CardRepository? cards, MasteryRepository? mastery}) async {
  final titles = await service.noteTitles();
  if (!navigator.mounted) return;
  await pushQuizRunner(navigator.context, quizzes: QuizRepository(service.edits.learning), quizId: quizId, cards: cards, mastery: mastery, noteTitles: titles, marker: quizMarker(service.canStudy ? service.studyComplete : null));
}
