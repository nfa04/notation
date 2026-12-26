import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/study_makers.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/ai/tutor.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/jobs/job.dart';
import 'package:notes/jobs/job_runner.dart';

/// A model that takes tools, scripted.
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling {
  _Model(this.replies);
  final List<AiToolReply> replies;
  var asked = 0;

  @override
  int get contextChars => 48000;
  @override
  String get id => 'fake';
  @override
  String get label => 'Fake';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => 'ok';

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    asked++;
    return replies.removeAt(0);
  }
}

class _Makers implements StudyMakers {
  final calls = <MakerCall>[];
  var broken = false;
  @override
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress}) async {
    calls.add(call);
    return Made(kind: MadeKind.text, noteIds: call.noteIds);
  }

  @override
  Future<bool> undo(Made made) async => true;
  @override
  Future<Set<String>> readable(Set<String> noteIds) async => broken ? throw StateError('database is closed') : noteIds;
}

class _Api extends ExtensionApi {}

Map<String, Object?> _plan({int steps = 2, String make = 'guide', List<String>? notes}) => {
      'title': 'Get ready',
      'steps': [for (var i = 0; i < steps; i++) {'make': make, 'label': 'Step $i', 'notes': ?notes}],
    };

void main() {
  group('what a call asks for', () {
    ({String title, List<JobStep> steps}) parse(Map<String, Object?> args) => parseJobPlan(args, allowed: {'a', 'b'}, fallback: {'a'});

    test('steps without notes get the open note', () {
      final plan = parse(_plan());
      expect(plan.title, 'Get ready');
      expect(plan.steps.map((s) => s.call.noteIds), everyElement({'a'}));
      expect(parse(_plan(notes: ['b'])).steps.first.call.noteIds, {'b'});
    });

    test('too few or too many steps, unknown makers, foreign notes and bad values are refused', () {
      for (final args in [
        _plan(steps: 1),
        _plan(steps: 9),
        _plan(make: 'delete'),
        _plan(notes: ['z']),
        _plan(notes: ['a', 'z']),
        <String, Object?>{'title': 'x', 'steps': 'all'},
        <String, Object?>{'title': 'x', 'steps': [{'make': 'quiz', 'count': 5000, 'label': 'q'}, {'make': 'cards', 'label': 'c'}]},
        <String, Object?>{'title': 'x', 'steps': [{'make': 'sessions', 'day': 'tomorrow', 'label': 's'}, {'make': 'cards', 'label': 'c'}]},
      ]) {
        expect(() => parse(args), throwsA(isA<ExtensionError>()), reason: '$args');
      }
    });
  });

  group('in a conversation', () {
    late _Makers makers;
    late JobRunner jobs;

    setUp(() {
      makers = _Makers();
      jobs = JobRunner(makers: makers);
      addTearDown(jobs.close);
    });

    AssistantChat chat(_Model model) => AssistantChat(
          ai: AiService(providers: [model]),
          index: () async => DocumentIndex(chunkText('Page 1', 0, 'Cells have mitochondria.')),
          agent: NoteAgent(api: _Api(), tools: const []),
          // (the note that is open is 'a')
          tutorDesk: TutorDesk(noteId: 'a', load: () async => false, save: (_) async {}, log: (_) async => false),
        )..jobs = jobs;

    test('asked for, about the open note: the job starts without a card and the turn ends', () async {
      final model = _Model([AiToolReply('', [AiToolCall('1', 'job_plan', _plan())])]);
      final c = chat(model);
      await c.ask('Make me a study set of this note');
      expect(model.asked, 1);
      final answer = c.messages.last;
      expect(answer.job, jobs.jobs.single.id);
      expect(answer.drew, contains('a'));
      expect(answer.text, isNotEmpty);
      expect(jobs.jobs.single.chatNoteId, 'a');
      expect(ChatMessage.fromJson(answer.toJson()).job, answer.job);
      // (the conversation is gone, the job goes on)
      c.dispose();
      for (var i = 0; i < 100 && makers.calls.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(makers.calls.length, 2);
    });

    test('started by the model, it asks first, on one card with the steps', () async {
      final model = _Model([
        AiToolReply('', [const AiToolCall('1', 'note_startEditing', {})]),
        AiToolReply('', [AiToolCall('2', 'job_plan', _plan())]),
        const AiToolReply('Then not.'),
      ]);
      final c = chat(model);
      var cards = 0;
      c.addListener(() {
        final asking = [for (final s in c.messages.lastOrNull?.steps ?? const <AgentStep>[]) if (s.state == AgentStepState.asking) s];
        if (asking.isEmpty) return;
        cards++;
        expect(asking.single.action.detail, allOf(contains('Step 0'), contains('Step 1')));
        c.decide(AgentChoice.deny);
      });
      await c.ask('What should I do about the exam?');
      expect(cards, greaterThan(0));
      expect(jobs.jobs, isEmpty);
    });

    test('a job that does not start leaves no answer pointing at one, and the turn goes on', () async {
      makers.broken = true;
      final model = _Model([
        AiToolReply('', [AiToolCall('1', 'job_plan', _plan())]),
        const AiToolReply('It did not start.'),
      ]);
      final c = chat(model);
      await c.ask('Make me a study set of this note');
      expect(model.asked, 2);
      expect(c.messages.last.job, isNull);
      expect(c.messages.last.text, 'It did not start.');
      expect(jobs.jobs, isEmpty);
    });

    test('two calls in one reply start one job', () async {
      final model = _Model([
        AiToolReply('', [AiToolCall('1', 'job_plan', _plan()), AiToolCall('2', 'job_plan', _plan(steps: 3))]),
      ]);
      await chat(model).ask('Make me a study set of this note');
      expect(jobs.jobs, hasLength(1));
      expect(jobs.jobs.single.drew, contains('a'));
    });

    test('a call with a foreign note starts nothing', () async {
      final model = _Model([
        AiToolReply('', [AiToolCall('1', 'job_plan', _plan(notes: ['z']))]),
        const AiToolReply('I cannot.'),
      ]);
      final c = chat(model);
      await c.ask('Make me a study set of this note');
      await jobs.ready;
      expect(jobs.jobs, isEmpty);
      expect(makers.calls, isEmpty);
      expect(c.messages.last.job, isNull);
    });

    test('a chat without a runner has no such tool', () async {
      final model = _Model([
        AiToolReply('', [AiToolCall('1', 'job_plan', _plan())]),
        const AiToolReply('No.'),
      ]);
      final c = chat(model)..jobs = null;
      await c.ask('Make me a study set of this note');
      expect(makers.calls, isEmpty);
    });
  });
}
