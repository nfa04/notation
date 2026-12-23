import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/reading_agent.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/extensions/extension_host.dart';

/// A model that answers from a list, and keeps what it was asked. It takes tools with the request and answers with calls (completeWithTools).
class _Model extends ChangeNotifier implements TextModelProvider, ToolCalling, ContextSized {
  final List<Object> script;
  final bool nativeFails;
  final Set<int> cutAt;
  _Model(this.script, {this.nativeFails = false, this.cutAt = const {}});

  final prompts = <AiPrompt>[];
  final specs = <List<AiToolSpec>>[];
  var asked = 0;

  @override
  int contextChars = 6000;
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

  Object _next() {
    final i = asked++;
    return script[i < script.length ? i : script.length - 1];
  }

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    if (cutAt.contains(asked)) cancel?.cutOff = true;
    return _next() as String;
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    if (nativeFails) throw ToolsNotSupported('no tools here');
    prompts.add(prompt);
    specs.add(tools);
    if (cutAt.contains(asked)) cancel?.cutOff = true;
    return _next() as AiToolReply;
  }
}

/// [canCallTools] follows the provider being a ToolCalling, which this one always is: [textOnly] hides that by wrapping the model.
class _TextOnly extends ChangeNotifier implements TextModelProvider, ContextSized {
  final _Model inner;
  _TextOnly(this.inner);
  @override
  int get contextChars => inner.contextChars;
  @override
  String get id => 'text';
  @override
  String get label => 'Text';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) =>
      inner.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
}

AgentTool _tool(String name, Future<String> Function(Map<String, Object?> args) run, {List<String>? seen}) => AgentTool(
      name: name,
      usage: '$name {"id"} : does a thing.',
      permission: null,
      describe: (args) => AgentAction('Doing $name'),
      run: (api, args) async {
        seen?.add('$name ${args.toString()}');
        return run(args);
      },
    );

String _call(String name, [String args = '{}']) => '<tool>{"name":"$name","args":$args}</tool>';

class _Api extends ExtensionApi {}

void main() {
  final api = _Api();

  group('what the assistant is allowed', () {
    test('only tools that look, and none that change or send', () {
      expect({for (final t in readingTools) t.name}, readingToolNames);
      for (final t in readingTools) {
        expect(t.changesNote, isFalse, reason: t.name);
      }
      for (final name in ['note.insertText', 'notes.create', 'tasks.add', 'notes.trash', 'reminders.add']) {
        expect(readingToolNames, isNot(contains(name)));
      }
    });
  });

  group('written calls (a model that takes no tools)', () {
    Future<(String, _Model, List<String>)> go(List<Object> replies, {List<AgentTool>? tools, int rounds = 8, int callsPerRound = 6, void Function(String)? onStep}) async {
      final model = _Model(replies);
      final seen = <String>[];
      final ai = AiService(providers: [_TextOnly(model)]);
      final out = await runReadingAgent(
        ai,
        api: api,
        system: 'You help.',
        request: 'What is in my notes?',
        tools: tools ?? [_tool('notes.read', (a) async => 'text of ${a['id']}', seen: seen), _tool('notes.search', (a) async => 'found', seen: seen)],
        rounds: rounds,
        callsPerRound: callsPerRound,
        onStep: onStep,
      );
      return (out, model, seen);
    }

    test('an answer with no call is the answer, at once', () async {
      final (out, model, _) = await go(['It is about cats.']);
      expect(out, 'It is about cats.');
      expect(model.asked, 1);
      expect(model.prompts.single.system, contains('<tool>'), reason: 'the model is told how to write a call');
      expect(model.prompts.single.system, contains('notes.read'));
    });

    test('a call is done, its result goes back, and the next reply is the answer', () async {
      final steps = <String>[];
      final (out, model, seen) = await go([_call('notes.read', '{"id":"n1"}'), 'Cats.'], onStep: steps.add);
      expect(out, 'Cats.');
      expect(seen.single, contains('n1'));
      expect(steps, ['Doing notes.read']);
      expect(model.prompts.last.user, contains('text of n1'));
      expect(model.prompts.last.history, hasLength(2));
    });

    test('the same call twice is not done twice', () async {
      final (out, model, seen) = await go([_call('notes.read', '{"id":"n1"}'), _call('notes.read', '{"id":"n1"}'), 'Done.']);
      expect(out, 'Done.');
      expect(seen, hasLength(1));
      expect(model.prompts.last.user, contains('done already'));
    });

    test('a tool that changes things is not there, and the model is told which are', () async {
      final (out, model, seen) = await go([_call('note.insertText', '{"text":"x"}'), 'OK.']);
      expect(out, 'OK.');
      expect(seen, isEmpty);
      expect(model.prompts.last.user, contains('there is no tool "note.insertText"'));
      expect(model.prompts.last.user, contains('notes.read'));
    });

    test('a tool given that is not a reading one is dropped from what the model is told', () async {
      final seen = <String>[];
      final (_, model, _) = await go(['Fine.'], tools: [_tool('notes.read', (a) async => 'x', seen: seen), _tool('notes.create', (a) async => 'made', seen: seen)]);
      expect(model.prompts.single.system, isNot(contains('notes.create')));
    });

    test('a call that cannot be read is reported to the model, not thrown', () async {
      final (out, model, _) = await go(['<tool>{not json}</tool>', 'Sorry.']);
      expect(out, 'Sorry.');
      expect(model.prompts.last.user, contains('Error'));
    });

    test('a tool that fails is reported with its reason, and the run goes on', () async {
      final tools = [
        _tool('notes.read', (a) async => throw ExtensionError('There is no such note.')),
        _tool('notes.search', (a) async => throw StateError('disk gone')),
      ];
      final (out, model, _) = await go([_call('notes.read', '{"id":"zz"}'), _call('notes.search', '{"q":"a"}'), 'Could not.'], tools: tools);
      expect(out, 'Could not.');
      expect(model.prompts[1].user, contains('Error in notes.read: There is no such note.'));
      expect(model.prompts[2].user, contains('Error in notes.search'));
      expect(model.prompts[2].user, contains('disk gone'));
    });

    test('a very long result is cut, so that it fits in what the model can take', () async {
      final tools = [_tool('notes.read', (a) async => 'w' * 100000)];
      final (_, model, _) = await go([_call('notes.read', '{"id":"big"}'), 'Done.'], tools: tools);
      final user = model.prompts.last.user;
      expect(user.length, lessThan(6000), reason: 'the result was cut to a third of the model\'s room, at least 1500 letters');
      expect(user, contains('...'));
    });

    test('only so many calls of one reply are done, the rest are said to be left', () async {
      final seen = <String>[];
      final many = [for (var i = 0; i < 5; i++) _call('notes.read', '{"id":"n$i"}')].join('\n');
      final (out, model, _) = await go([many, 'Done.'], callsPerRound: 2, tools: [_tool('notes.read', (a) async => 'ok', seen: seen)]);
      expect(out, 'Done.');
      expect(seen, hasLength(2));
      expect(model.prompts.last.user, contains('too many calls'));
    });

    test('a model that never stops calling is stopped after its rounds, with an error', () async {
      var n = 0;
      final tools = [_tool('notes.read', (a) async => 'x')];
      final model = _Model([for (var i = 0; i < 20; i++) _call('notes.read', '{"id":"n${n++}"}')]);
      final ai = AiService(providers: [_TextOnly(model)]);
      await expectLater(
        runReadingAgent(ai, api: api, system: 's', request: 'r', tools: tools, rounds: 4),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('did not finish'))),
      );
      expect(model.asked, 4);
    });

    test('in the last round what is written beside a call is the answer, and the call is not done', () async {
      final seen = <String>[];
      final model = _Model(['Let me look. ${_call('notes.read', '{"id":"a"}')}', 'Final words ${_call('notes.read', '{"id":"b"}')}']);
      final ai = AiService(providers: [_TextOnly(model)]);
      final out = await runReadingAgent(ai, api: api, system: 's', request: 'r', rounds: 2, tools: [_tool('notes.read', (a) async => 'x', seen: seen)]);
      expect(out, 'Final words');
      expect(seen, hasLength(1), reason: 'only the first round\'s call was done');
    });

    test('stopping by the person ends it with an error, also when the model had just answered', () async {
      final cancel = AiCancel();
      final model = _Model(['answer']);
      final ai = AiService(providers: [_TextOnly(model)]);
      cancel.cancel();
      await expectLater(runReadingAgent(ai, api: api, system: 's', request: 'r', tools: [_tool('notes.read', (a) async => 'x')], cancel: cancel), throwsA(isA<StateError>()));
    });

    test('a model with no provider gives the error of the service', () async {
      final ai = AiService(providers: []);
      await expectLater(runReadingAgent(ai, api: api, system: 's', request: 'r'), throwsA(anything));
    });
  });

  group('calls the service takes (a model with tools)', () {
    test('the model is given only reading tools, and its calls are done under the names we know', () async {
      final seen = <String>[];
      final model = _Model([
        AiToolReply('', [const AiToolCall('c1', 'notes_read', {'id': 'n1'})]),
        const AiToolReply('All good.'),
      ]);
      final ai = AiService(providers: [model]);
      final out = await runReadingAgent(ai, api: api, system: 's', request: 'r', tools: [_tool('notes.read', (a) async => 'body', seen: seen), _tool('notes.create', (a) async => 'x')]);
      expect(out, 'All good.');
      expect(seen.single, contains('n1'));
      expect(model.specs.first.map((s) => s.name), ['notes_read']);
      // the answer of the tool goes back under the id of the call
      final back = model.prompts.last.history;
      expect(back.any((t) => t.resultOf == 'c1' && t.text.contains('body')), isTrue);
    });

    test('a call the service could not read arrives as an error text, not an exception', () async {
      final model = _Model([
        AiToolReply('', [const AiToolCall('c1', 'notes_read', {}, error: 'bad arguments')]),
        const AiToolReply('Fine.'),
      ]);
      final out = await runReadingAgent(AiService(providers: [model]), api: api, system: 's', request: 'r', tools: [_tool('notes.read', (a) async => 'x')]);
      expect(out, 'Fine.');
      expect(model.prompts.last.history.last.text, contains('bad arguments'));
    });

    test('a service that does not take tools in the first round is asked with written calls instead', () async {
      final model = _Model([_call('notes.read', '{"id":"q"}'), 'Written.'], nativeFails: true);
      final seen = <String>[];
      final out = await runReadingAgent(AiService(providers: [model]), api: api, system: 's', request: 'r', tools: [_tool('notes.read', (a) async => 'x', seen: seen)]);
      expect(out, 'Written.');
      expect(seen, hasLength(1));
    });

    test('automatically continues a cut-off final reply after native tool calls without orphaned tool turns', () async {
      final model = _Model(
        [
          AiToolReply('', [const AiToolCall('c1', 'notes_read', {'id': 'n1'})]),
          const AiToolReply('First half of'),
          'the final answer.',
        ],
        cutAt: {1},
      );
      final out = await runReadingAgent(
        AiService(providers: [model]),
        api: api,
        system: 's',
        request: 'r',
        tools: [_tool('notes.read', (a) async => 'body')],
      );
      expect(out, 'First half of the final answer.');
      expect(model.prompts.last.history.every((t) => t.calls.isEmpty && t.resultOf == null), isTrue);
      expect(model.prompts.last.user, contains('cut off'));
    });

    test('drops the trailing half-sentence if the continuation is also cut off', () async {
      final model = _Model(
        ['First sentence. Start of', 'second sent'],
        cutAt: {0, 1},
      );
      final out = await runReadingAgent(
        AiService(providers: [_TextOnly(model)]),
        api: api,
        system: 's',
        request: 'r',
        tools: [_tool('notes.read', (a) async => 'body')],
      );
      expect(out, 'First sentence.');
    });
  });
}
