import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../ai/flashcards.dart';
import '../ai/note_knowledge.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../graph/graph_service.dart';
import '../graph/study.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/mastery.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart';
import '../style/platform_dialog.dart';
import 'graph_study.dart' show graphStudyFacts;
import 'hub/common.dart';
import 'note_picker_dialog.dart';
import 'quiz_launch.dart';

/// Asks what a quiz is to be made from (a note, a deck of cards or a topic of a map, within [scope]), how many questions and of what
/// kinds, makes it with the model of [graphs] and keeps it. The answer is its id; null: given up.
Future<String?> showQuizGenerator(BuildContext context, {required NoteRepository repository, required GraphService graphs, required HubScope scope, CardRepository? cards}) =>
    showDialog<String>(context: context, builder: (_) => _Generator(repository: repository, graphs: graphs, scope: scope, cards: cards));

enum _Source { note, deck, topic }

/// A deck or a topic that can be chosen, and the facts it gives.
typedef _Choice = ({String name, Future<List<StudyFact>> Function() facts});

class _Generator extends StatefulWidget {
  final NoteRepository repository;
  final GraphService graphs;
  final HubScope scope;
  final CardRepository? cards;

  const _Generator({required this.repository, required this.graphs, required this.scope, this.cards});

  @override
  State<_Generator> createState() => _GeneratorState();
}

class _GeneratorState extends State<_Generator> {
  var _source = _Source.note;
  String? _noteId;
  List<_Choice> _decks = const [], _topics = const [];
  _Choice? _deck, _topic;
  var _count = 8;
  final _types = {QuizType.choice};

  @override
  void initState() {
    super.initState();
    unawaited(_loadChoices());
  }

  Future<void> _loadChoices() async {
    final decks = <_Choice>[], topics = <_Choice>[];
    final scope = widget.scope, cards = widget.cards;
    if (cards != null) {
      final loaded = await loadHubDecks(cards, DateTime.now());
      for (final d in loaded.decks) {
        if (!scope.hasDeck(d.group, loaded.info[d.group]) || d.count == 0) continue;
        decks.add((name: deckName(d.group, scope.noteTitles, loaded.info), facts: () => _deckFacts(d.group)));
      }
    }
    await widget.graphs.refresh();
    for (final g in widget.graphs.graphs) {
      if (g.mode != 'facts' || !(scope.all || scope.hasFolder(g.folderId))) continue;
      final graph = await widget.graphs.load(g.id);
      if (graph == null) continue;
      for (final c in graph.clusters) {
        final facts = graphStudyFacts(graph, c.id);
        if (facts.isNotEmpty) topics.add((name: '${g.name} · ${c.label}', facts: () async => facts));
      }
    }
    if (mounted) {
      setState(() {
        _decks = decks;
        _topics = topics;
      });
    }
  }

  /// The question and answer cards of a deck as facts (cards that hide a part of a picture have no text to ask about).
  Future<List<StudyFact>> _deckFacts(String group) async {
    final cards = widget.cards!;
    final meta = await cards.learning.allCardMeta(), hand = await cards.handDecks();
    final all = [for (final c in await cards.all(suspended: false)) if (CardRepository.groupOf(c, meta, hand) == group) c];
    return [
      for (final c in all)
        if (RegionCard.of(c.card) == null)
          StudyFact('', '${c.card.faces.$1} ${c.card.faces.$2}', noteId: MasteryIndex.isNoteSource(c.source) ? c.source : null, page: c.card.page),
    ];
  }

  Future<void> _pickNote() async {
    final id = await showDialog<String>(
      context: context,
      builder: (context) => NotePickerDialog(notes: [for (final n in widget.scope.notes) if (!n.locked && widget.scope.hasNote(n.id)) n], title: 'Which note is it about?'),
    );
    if (id != null && mounted) setState(() => _noteId = id);
  }

  bool get _ready => _types.isNotEmpty && (switch (_source) { _Source.note => _noteId != null, _Source.deck => _deck != null, _Source.topic => _topic != null });

  Future<void> _make() async {
    final id = await runQuizWork<String>(context, (cancel) async {
      final budget = widget.graphs.ai?.contextChars ?? 6000;
      final String name;
      final List<StudyFact> facts;
      if (_source == _Source.note) {
        name = widget.scope.noteTitles[_noteId] ?? tr('Quiz');
        facts = [for (final c in await chunksOfNote(widget.repository, _noteId!)) StudyFact('', c.text, noteId: _noteId, page: c.page)];
      } else {
        final chosen = _source == _Source.deck ? _deck! : _topic!;
        name = chosen.name;
        facts = await unlockedFacts(widget.repository, await chosen.facts());
      }
      if (facts.isEmpty) throw StateError(tr('There is no text to make a quiz from.'));
      final questions = await generateQuestions(widget.graphs.studyComplete, facts, _count, _types, cancel, budget: budget, parallel: widget.graphs.studyParallel);
      if (cancel.cancelled) throw StateError(tr('(stopped)'));
      if (questions.isEmpty) throw StateError(tr('The AI did not write any usable questions. Try again.'));
      return QuizRepository(LearningRepository(widget.repository.database)).create(name: name, courseId: widget.scope.courseId, origin: Quiz.generated, questions: questions);
    });
    if (id != null && mounted) Navigator.pop(context, id);
  }

  Widget _choices(String key, List<_Choice> choices, _Choice? chosen, String none, ValueChanged<_Choice?> onChanged) => choices.isEmpty
      ? Text.verbatim(none)
      : DropdownButton<_Choice>(
          key: ValueKey(key),
          isExpanded: true,
          value: chosen,
          hint: Text.verbatim(tr('Choose')),
          items: [for (final (i, c) in choices.indexed) DropdownMenuItem(key: ValueKey('$key-$i'), value: c, child: Text.verbatim(c.name, maxLines: 1, overflow: TextOverflow.ellipsis))],
          onChanged: onChanged,
        );

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Generate a quiz'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('From'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                ChoiceChip(key: const ValueKey('generate-from-note'), label: const Text('A note'), selected: _source == _Source.note, onSelected: (_) => setState(() => _source = _Source.note)),
                if (widget.cards != null)
                  ChoiceChip(key: const ValueKey('generate-from-deck'), label: const Text('A deck of cards'), selected: _source == _Source.deck, onSelected: (_) => setState(() => _source = _Source.deck)),
                ChoiceChip(key: const ValueKey('generate-from-topic'), label: const Text('A topic of a map'), selected: _source == _Source.topic, onSelected: (_) => setState(() => _source = _Source.topic)),
              ]),
              const SizedBox(height: 8),
              switch (_source) {
                _Source.note => OutlinedButton(
                    key: const ValueKey('generate-note'), onPressed: _pickNote, child: Text.verbatim(widget.scope.noteTitles[_noteId] ?? tr('Choose a note'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                _Source.deck => _choices('generate-deck', _decks, _deck, tr('There are no cards here yet.'), (v) => setState(() => _deck = v)),
                _Source.topic => _choices('generate-topic', _topics, _topic, tr('There is no map with facts here yet.'), (v) => setState(() => _topic = v)),
              },
              const SizedBox(height: 16),
              const Text('Questions'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final n in const [5, 8, 12]) ChoiceChip(key: ValueKey('generate-count-$n'), label: Text.verbatim('$n'), selected: _count == n, onSelected: (_) => setState(() => _count = n)),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final t in generatedQuizTypes)
                  FilterChip(
                    key: ValueKey('generate-type-${t.wire}'),
                    label: Text(t == QuizType.choice ? 'Multiple choice' : 'Written answer'),
                    selected: _types.contains(t),
                    onSelected: (on) => setState(() => on ? _types.add(t) : _types.remove(t)),
                  ),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('generate-go'), onPressed: _ready ? _make : null, child: const Text('Generate')),
        ],
      );
}
