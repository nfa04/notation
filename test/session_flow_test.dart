import 'package:flutter_test/flutter_test.dart';
import 'package:notes/review/routine.dart';
import 'package:notes/review/session_flow.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_schedule.dart';

StudyUnit _unit(String id, {int? from, int? to, String note = 'n'}) => StudyUnit(id: id, noteId: note, title: id, fromPage: from, toPage: to, minutes: 20);

final _units = {'a': _unit('a', from: 0, to: 9), 'b': _unit('b', from: 10, to: 19), 'm': _unit('m', note: '')};
StudyUnit? _of(String id) => _units[id];

Routine get _guided => Routine.builtInOf(Routine.guided)!;
Routine get _quick => Routine.builtInOf(Routine.quick)!;

const _items = [
  SessionItem(WorkKind.cards, minutes: 5),
  SessionItem(WorkKind.learn, unitId: 'a', from: 0, to: 0.5, minutes: 20),
  SessionItem(WorkKind.review, unitId: 'b', minutes: 10),
  SessionItem(WorkKind.mistakes, unitId: 'a', minutes: 5),
  SessionItem(WorkKind.quiz, unitId: 'b', minutes: 10),
];

List<String> _ids(List<FlowStep> f) => [for (final s in f) s.id];

void main() {
  test('the parts of a session: what is read first, then what is only practised, one part a unit', () {
    final parts = partsOfSession(const [
      SessionItem(WorkKind.quiz, unitId: 'm', minutes: 5),
      SessionItem(WorkKind.learn, unitId: 'a', from: 0, to: 0.3, minutes: 5),
      SessionItem(WorkKind.review, unitId: 'a', from: 0.5, to: 0.8, minutes: 5),
      SessionItem(WorkKind.learn, unitId: 'gone', minutes: 5),
      SessionItem(WorkKind.lastLook, minutes: 5),
    ], _of);
    expect([for (final p in parts) (p.id, p.from, p.to, p.read)], [('a', 0.0, 0.8, true), ('m', 0.0, 1.0, false)]);
    expect(pagesOfShare(_units['a']!, 0, 0.8), (0, 7));
    expect(pagesOfShare(_units['b']!, 0.5, 1), (15, 19));
    expect(pagesOfShare(_units['m']!, 0, 1), isNull);
  });

  test('steps with nothing to do are passed over, and what no step is for is listed at the end', () {
    final parts = partsOfSession(_items, _of);
    final flow = sessionFlow(_guided, parts: parts, items: _items, facts: const FlowFacts(dueCards: 3, quiz: {'b'}));
    // (no warm-up: nothing to ask; the mistakes have no step in this routine)
    expect(_ids(flow), ['slides', 'overview', 'cards', 'quiz', 'also']);
    expect(flow.last.items, [3]);
    expect(flow[3].parts.map((p) => p.id), ['b']);
    expect(flow[0].parts.map((p) => p.id), ['a', 'b']);
  });

  test('a last look and a routine with nothing to do', () {
    const items = [SessionItem(WorkKind.lastLook, minutes: 20)];
    final flow = sessionFlow(_guided, parts: partsOfSession(items, _of), items: items, facts: const FlowFacts(dueCards: 2));
    expect(_ids(flow), ['cards', 'also']);
    expect(flow.last.items, [0]);
    expect(sessionFlow(_quick, parts: const []), isEmpty);
  });

  test('no cards due and no mistakes left: their items are not listed, and count once something was gone through', () {
    final parts = partsOfSession(_items, _of);
    final routine = _guided.copyWith(steps: [..._guided.steps, RoutineStep(StepKind.mistakes)]);
    const facts = FlowFacts();
    final flow = sessionFlow(routine, parts: parts, items: _items, facts: facts);
    expect(_ids(flow), ['slides', 'overview', 'also']);
    expect(flow.last.items, [4], reason: 'nothing can be quizzed: the quiz stays in sight');
    expect(doneItems(_items, flow, const {}, routine, facts), isEmpty);
    expect(doneItems(_items, flow, const {'slides'}, routine, facts), {0, 1, 2, 3});
    expect(doneItems(_items, flow, const {'overview'}, routine, facts), {0, 3}, reason: 'reading is done with its pages');
  });

  test('what was gone through marks its items, a skipped step does not', () {
    final parts = partsOfSession(_items, _of);
    final routine = _guided.copyWith(steps: [..._guided.steps, RoutineStep(StepKind.mistakes)]);
    const facts = FlowFacts(dueCards: 3, mistakes: {'a'}, quiz: {'b'});
    final flow = sessionFlow(routine, parts: parts, items: _items, facts: facts);
    expect(_ids(flow), ['slides', 'overview', 'cards', 'quiz', 'mistakes']);
    expect(doneItems(_items, flow, const {'cards', 'mistakes'}, routine, facts), {0, 3});
    expect(doneItems(_items, flow, _ids(flow).toSet(), routine, facts), {0, 1, 2, 3, 4});
  });

  test('part by part: pages and summary of one part, then of the next, then the cards and the quiz', () {
    final parts = partsOfSession(_items, _of);
    final flow = sessionFlow(_guided.copyWith(byPart: true), parts: parts, items: _items, facts: const FlowFacts(dueCards: 1, warmup: {'b'}, quiz: {'a', 'b'}));
    expect(_ids(flow), ['slides:a', 'overview:a', 'slides:b', 'overview:b', 'cards', 'quiz', 'also']);
    expect(doneItems(_items, flow, const {'slides:a'}, _guided, const FlowFacts(dueCards: 1)), {1});
  });

  test('a step that was gone through or is in front stays when there is nothing left of it, and repeats have ids of their own', () {
    final parts = partsOfSession(_items, _of);
    final routine = Routine(id: 'r', steps: [RoutineStep(StepKind.cards), RoutineStep(StepKind.own, text: 'Break'), RoutineStep(StepKind.own, text: 'Again'), RoutineStep(StepKind.cards, todayOnly: true)]);
    expect(_ids(sessionFlow(routine, parts: parts)), ['own', 'own#1']);
    expect(_ids(sessionFlow(routine, parts: parts, keep: const {'cards'})), ['cards', 'own', 'own#1']);
    expect(_ids(sessionFlow(routine, parts: parts, facts: const FlowFacts(partCards: 1))), ['own', 'own#1', 'cards#1']);
  });

  test('without a plan: parts and no items', () {
    final parts = [GuidedPart(_units['a']!), GuidedPart(_units['m']!)];
    final flow = sessionFlow(_guided, parts: parts, facts: const FlowFacts(quiz: {'a'}));
    expect(_ids(flow), ['slides', 'overview', 'quiz']);
    expect(flow[0].parts.map((p) => p.id), ['a'], reason: 'a part written by hand has no pages');
  });

  test('coach step covers learn and review items and respects byPart', () {
    final parts = partsOfSession(_items, _of);
    final coached = Routine.builtInOf(Routine.coached)!;
    const facts = FlowFacts(dueCards: 2, quiz: {'b'});

    final flow = sessionFlow(coached, parts: parts, items: _items, facts: facts);
    expect(_ids(flow), ['coach', 'cards', 'quiz', 'also']);
    expect(flow[0].parts.map((p) => p.id), ['a', 'b']);
    expect(unplacedItems(_items, flow, coached, facts), [3], reason: 'coach covers learn and review; only mistakes is unplaced');
    expect(doneItems(_items, flow, const {'coach'}, coached, facts), {1, 2});

    final byPart = coached.copyWith(byPart: true);
    final partFlow = sessionFlow(byPart, parts: parts, items: _items, facts: facts);
    expect(_ids(partFlow), ['coach:a', 'coach:b', 'cards', 'quiz', 'also']);
    expect(partFlow[0].parts.map((p) => p.id), ['a']);
    expect(partFlow[1].parts.map((p) => p.id), ['b']);
    expect(doneItems(_items, partFlow, const {'coach:a'}, byPart, facts), {1});
    expect(doneItems(_items, partFlow, const {'coach:a', 'coach:b'}, byPart, facts), {1, 2});
  });
}
