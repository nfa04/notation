import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/ai_texts.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_lookup.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';

typedef _Answer = Future<AiToolReply> Function(AiPrompt prompt, void Function(String partial)? onPartial, AiCancel? cancel);

/// A model that takes tools, scripted: each request is answered by [answer].
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling {
  _Model({this.chars = 48000, _Answer? answer}) : answer = answer ?? _say('ok');
  int chars;
  _Answer answer;
  final prompts = <AiPrompt>[];

  /// Whether each request was one with tools.
  final withTools = <bool>[];

  /// How much room each request with tools left for the answer.
  final rooms = <int>[];

  @override
  int get contextChars => chars;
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
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    withTools.add(false);
    return (await answer(prompt, onPartial, cancel)).text;
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    prompts.add(prompt);
    withTools.add(true);
    rooms.add(maxTokens);
    return answer(prompt, onPartial, cancel);
  }
}

_Answer _say(String text) => (p, onPartial, cancel) async {
      onPartial?.call(text);
      return AiToolReply(text);
    };

/// Answers one reply after the other.
_Answer _script(List<AiToolReply> replies) => (p, onPartial, cancel) async {
      final r = replies.removeAt(0);
      if (r.text.isNotEmpty) onPartial?.call(r.text);
      return r;
    };

class _Api extends ExtensionApi {}

AgentTool _tool(String name, Future<String> Function(Map<String, Object?> args) run, {ExtensionPermission? permission}) =>
    AgentTool(name: name, usage: '$name {} : x', permission: permission, describe: (args) => AgentAction('$name ${args['k'] ?? ''}'), run: (api, args) => run(args));

AiToolCall _c(String id, String name, [String k = '']) => AiToolCall(id, name.replaceAll('.', '_'), {'k': k});

DocumentIndex _doc([String text = 'The mitochondria is the powerhouse.']) => DocumentIndex(chunkText('Page 1', 0, text));

/// Everything of a request.
String _whole(AiPrompt p) => [p.system, for (final t in p.history) t.text, p.user].join('\n');

bool _isLastAsk(AiPrompt p) => p.user.contains(AiTexts.outOfRounds.standard);

AssistantChat _chat(_Model model, {List<AgentTool> tools = const [], Set<ExtensionPermission> granted = const {}, Future<DocumentIndex> Function()? index, NoteContext Function()? where}) =>
    AssistantChat(
      ai: AiService(providers: [model]),
      index: index ?? () async => _doc(),
      agent: NoteAgent(api: _Api(), tools: tools),
      granted: granted,
      whereAmI: where,
    );

void main() {
  group('rounds', () {
    _Answer endless({String last = 'Half is done.', bool fail = false}) {
      var n = 0;
      return (p, onPartial, cancel) async {
        if (!_isLastAsk(p)) return AiToolReply('', [_c('c${n++}', 'note.get', '$n')]);
        if (fail) throw StateError('network down');
        onPartial?.call(last);
        return AiToolReply(last);
      };
    }

    for (final (chars, rounds) in [(48000, 24), (3000, 8)]) {
      test('a model of $chars characters has $rounds rounds, then says without tools what is left', () async {
        final model = _Model(chars: chars, answer: endless());
        final chat = _chat(model, tools: [_tool('note.get', (_) async => 'x')]);
        await chat.ask('Add a lot');
        expect(model.prompts.length, rounds + 1);
        expect(model.withTools.last, isFalse);
        final answer = chat.messages.last;
        expect(answer.text, 'Half is done.');
        expect(answer.unfinished, isTrue);
        expect(ChatMessage.fromJson(answer.toJson()).unfinished, isTrue);
      });
    }

    test('when that last request fails, the plain sentence is shown; going on asks for the rest', () async {
      final model = _Model(chars: 3000, answer: endless(fail: true));
      final chat = _chat(model, tools: [_tool('note.get', (_) async => 'x')]);
      await chat.ask('Add a lot');
      expect(chat.messages.last.text, contains('stopped after 8 rounds'));
      model.answer = _say('All done.');
      await chat.goOn();
      expect(chat.messages.length, 4);
      expect(chat.messages[2].text, 'Go on with the rest');
      expect(_whole(model.prompts.last), contains('Add a lot'));
      expect(chat.messages.last.unfinished, isFalse);
      await chat.goOn();
      expect(chat.messages.length, 4, reason: 'nothing is left');
    });

    test('a model that takes much may make ten calls at once', () async {
      final model = _Model(answer: _script([
        AiToolReply('', [for (var i = 0; i < 12; i++) _c('c$i', 'note.get', '$i')]),
        const AiToolReply('Done.'),
      ]));
      final chat = _chat(model, tools: [_tool('note.get', (_) async => 'x')]);
      await chat.ask('Read');
      expect(chat.messages.last.steps.length, 10);
      expect(model.prompts.last.history.where((t) => t.text.contains('too many calls')).length, 2);
    });
  });

  group('calls at the same time', () {
    test('neighbouring reads overlap, and their results keep the order of the calls', () async {
      final gates = {'a': Completer<String>(), 'b': Completer<String>()};
      final started = <String>[];
      Future<String> read(Map<String, Object?> args) {
        started.add('${args['k']}');
        return gates[args['k']]!.future;
      }

      final model = _Model(answer: _script([
        AiToolReply('', [_c('1', 'note.get', 'a'), _c('2', 'note.inspect', 'b')]),
        const AiToolReply('Both read.'),
      ]));
      final chat = _chat(model, tools: [_tool('note.get', read), _tool('note.inspect', read)]);
      final done = chat.ask('Read both');
      await pumpEventQueue();
      expect(started, ['a', 'b'], reason: 'the second does not wait for the first');
      gates['b']!.complete('second');
      await pumpEventQueue();
      gates['a']!.complete('first');
      await done;
      expect([for (final t in model.prompts.last.history) if (t.resultOf != null) t.text], ['note.get: first', 'note.inspect: second']);
      expect(chat.messages.last.steps.map((s) => s.action.summary), ['note.get a', 'note.inspect b']);
      expect(chat.messages.last.acted, isFalse);
    });

    test('a change is not overtaken by the reads around it, and the same read twice runs once', () async {
      final log = <String>[];
      Future<String> run(String what) async {
        log.add('start $what');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        log.add('end $what');
        return what;
      }

      final model = _Model(answer: _script([
        AiToolReply('', [_c('1', 'note.get', 'a'), _c('2', 'note.setTitle', 't'), _c('3', 'note.get', 'b'), _c('4', 'note.get', 'b')]),
        const AiToolReply('Done.'),
      ]));
      final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
        _tool('note.get', (a) => run('${a['k']}')),
        _tool('note.setTitle', (a) => run('change'), permission: ExtensionPermission.noteWrite),
      ]);
      await chat.ask('Change it, between two reads');
      expect(log, ['start a', 'end a', 'start change', 'end change', 'start b', 'end b']);
      final results = [for (final t in model.prompts.last.history) if (t.resultOf != null) t.text];
      expect(results.last, contains(AiTexts.repeatedTool.standard));
      expect(chat.messages.last.acted, isTrue);
    });
  });

  test('what was read before a change can be read again after it', () async {
    var text = 'old';
    final model = _Model(answer: _script([
      AiToolReply('', [_c('1', 'note.get', 'a')]),
      AiToolReply('', [_c('2', 'note.get', 'a'), _c('3', 'note.setTitle', 't')]),
      AiToolReply('', [_c('4', 'note.get', 'a'), _c('5', 'note.setTitle', 't')]),
      const AiToolReply('Done.'),
    ]));
    final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
      _tool('note.get', (a) async => text),
      _tool('note.setTitle', (a) async => text = 'new', permission: ExtensionPermission.noteWrite),
    ]);
    await chat.ask('Change it and look');
    final said = {for (final t in model.prompts.last.history) if (t.resultOf != null) t.resultOf: t.text};
    expect(said['1'], 'note.get: old');
    expect(said['2'], contains(AiTexts.repeatedTool.standard));
    expect(said['4'], 'note.get: new');
    expect(said['5'], contains(AiTexts.repeatedTool.standard), reason: 'the change itself is not made twice');
  });

  test('lines that are to become a table are not deleted first', () async {
    final done = <String>[];
    final model = _Model(answer: _script([
      const AiToolReply('', [AiToolCall('1', 'note_deleteText', {'text': 'Granite is grey.'})]),
      const AiToolReply('', [AiToolCall('2', 'note_replaceText', {'find': 'Granite is grey.', 'replacement': '| Granite | grey |'})]),
      const AiToolReply('', [AiToolCall('3', 'note_deleteText', {'text': 'Granite is grey.'})]),
      const AiToolReply('Done.'),
    ]));
    final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
      for (final name in ['note.deleteText', 'note.replaceText']) _tool(name, (a) async { done.add(name); return 'Done.'; }, permission: ExtensionPermission.noteWrite),
    ]);
    await chat.ask('Turn this sentence into a table.');
    expect(done, ['note.replaceText', 'note.deleteText']);
  });

  test('both of two are changed, also when the model stops after the first', () async {
    final said = <String>[], changed = <String>[];
    AiToolReply heading(String line) => AiToolReply('', [AiToolCall(line, 'note_replaceText', {'find': line, 'replacement': '# $line'})]);
    final replies = [heading('Log'), const AiToolReply('Done.'), heading('To look up'), const AiToolReply('Both are headings now.')];
    final model = _Model(answer: (prompt, _, _) async {
      said.add(prompt.user);
      return replies.removeAt(0);
    });
    final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
      _tool('note.replaceText', (a) async {
        changed.add('${a['find']}');
        return 'Done: replaced in 1 place.';
      }, permission: ExtensionPermission.noteWrite),
    ]);
    await chat.ask('Make those two a heading.');
    expect(changed, ['Log', 'To look up']);
    expect(chat.messages.last.text, 'Both are headings now.');
    expect(said.any((s) => s.contains('changed only one')), isTrue);
  });

  test('a change that failed and nothing said after it is not "Done"', () async {
    var asked = 0;
    final model = _Model(answer: (prompt, _, _) async => asked++ == 0 ? const AiToolReply('', [AiToolCall('1', 'note_replaceText', {'find': 'x', 'replacement': 'y'})]) : const AiToolReply(''));
    final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
      _tool('note.replaceText', (a) async => throw ExtensionError('This text is not in the note.'), permission: ExtensionPermission.noteWrite),
    ]);
    await chat.ask('Replace x by y in the note.');
    expect(chat.messages.last.text, '(Nothing was changed.)');
    expect(chat.messages.last.failed, isTrue);
  });

  test('a model that asks for the same again and again gets no tools any more, and answers', () async {
    var n = 0;
    final model = _Model(answer: (prompt, _, _) async => prompt.user.contains(AiTexts.inCircles.standard) ? const AiToolReply('Here is what I know.') : AiToolReply('', [_c('${n++}', 'note.get', 'a')]));
    final chat = _chat(model, tools: [_tool('note.get', (a) async => 'nothing there')]);
    await chat.ask('What does it say?');
    expect(model.withTools, [true, true, true, true, false]);
    expect(chat.messages.last.text, 'Here is what I know.');
    expect(chat.messages.last.unfinished, isFalse);

    // (nothing but another call comes even then: asked once more, without a trace of the calls)
    final stubborn = _Model(answer: (prompt, _, _) async => !prompt.user.contains(AiTexts.inCircles.standard) ? AiToolReply('', [_c('${n++}', 'note.get', 'a')]) : AiToolReply(prompt.user.contains('found so far') ? 'It says nothing.' : ''));
    final again = _chat(stubborn, tools: [_tool('note.get', (a) async => 'nothing there')]);
    await again.ask('What does it say?');
    expect(again.messages.last.text, 'It says nothing.');
    expect(again.messages.last.failed, isFalse);
    expect(stubborn.prompts.last.user, allOf(contains('What does it say?'), contains('nothing there')));

    // (it says that it changed the note, and did not)
    final claims = _Model(answer: (prompt, _, _) async => !prompt.user.contains(AiTexts.inCircles.standard) ? AiToolReply('', [_c('${n++}', 'note.get', 'a')]) : AiToolReply(prompt.user.contains(AiTexts.onlySaid.standard) ? 'Greece had three periods.' : 'I added a new section to the note with an overview.'));
    final third = _chat(claims, tools: [_tool('note.get', (a) async => 'nothing there')]);
    await third.ask('What does it say?');
    expect(third.messages.last.text, 'Greece had three periods.');
  });

  test('the same text is not added a second time at another place, but may be tried again when it did not work', () async {
    final wrote = <String>[];
    final model = _Model(answer: _script([
      const AiToolReply('', [AiToolCall('1', 'note_insertText', {'text': 'New.', 'after': 'nowhere'})]),
      const AiToolReply('', [AiToolCall('2', 'note_insertText', {'text': 'New.', 'after': 'Keys'})]),
      const AiToolReply('', [AiToolCall('3', 'note_insertText', {'text': ' New.\n'})]),
      const AiToolReply('Added.'),
    ]));
    final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [
      _tool('note.insertText', (a) async {
        if (a['after'] == 'nowhere') throw ExtensionError('not there');
        wrote.add('${a['text']}');
        return 'Done.';
      }, permission: ExtensionPermission.noteWrite),
    ]);
    await chat.ask('Add it');
    expect(wrote, ['New.']);
  });

  test('a service that counts the room for the answer is asked again with less of it, and the same text', () async {
    var n = 0;
    final model = _Model(answer: (p, onPartial, cancel) async {
      if (n++ == 0) throw StateError('413: Request too large on tokens per minute (TPM): Limit 8000, Requested 8093, please reduce');
      return const AiToolReply('Fits.');
    });
    final chat = _chat(model, tools: [_tool('note.get', (_) async => 'x')], index: () async => _doc('Words about cells. ' * 100));
    await chat.ask('What is in it?');
    expect(chat.messages.last.text, 'Fits.');
    expect(model.rooms.last, model.rooms.first - 193);
    expect(model.prompts.last.user, model.prompts.first.user);
    expect(tokensOver('Limit 8,000, Requested 9,500'), 1500);
    expect(tokensOver('context length exceeded'), isNull);
  });

  group('stop and the work shown', () {
    test('what was written stays when the person stops', () async {
      final gate = Completer<void>();
      final model = _Model(answer: (p, onPartial, cancel) async {
        onPartial?.call('Half of it');
        await gate.future;
        return const AiToolReply('Half of it');
      });
      final chat = _chat(model);
      final done = chat.ask('Tell me');
      await pumpEventQueue();
      chat.stop();
      gate.complete();
      await done;
      expect(chat.messages.last.text, 'Half of it');
    });

    test('words next to a call are a line of the work, not of the answer; a stop during a call leaves (stopped)', () async {
      final gate = Completer<String>();
      final model = _Model(answer: _script([AiToolReply('Looking it up.', [_c('1', 'note.get')])]));
      final chat = _chat(model, tools: [_tool('note.get', (_) => gate.future)]);
      final done = chat.ask('Find it');
      await pumpEventQueue();
      chat.stop();
      gate.complete('x');
      await done;
      final answer = chat.messages.last;
      expect(answer.text, '(stopped)');
      expect([for (final s in answer.steps) (s.isNote, s.reads)], [(true, true), (false, true)]);
      expect(answer.steps.first.action.summary, 'Looking it up.');
    });
  });

  group('asking again', () {
    const quote = SelectionReading(kind: SelectionKind.documentText, text: 'the quoted words');

    test('retry keeps the quote', () async {
      final model = _Model(chars: 3000);
      final chat = _chat(model);
      await chat.ask('What is this?', quote: quote);
      await chat.retry();
      expect(chat.messages.length, 2);
      expect(model.prompts.last.user, contains('the quoted words'));
      expect(chat.messages.first.quote, same(quote));
    });

    test('the last question is edited: the quote stays, and only the notes still named', () async {
      final model = _Model(chars: 3000);
      final chat = _chat(model);
      await chat.ask('Compare @Acids and @Bases', quote: quote, refs: const [NoteRef('1', 'Acids'), NoteRef('2', 'Bases')]);
      await chat.editLast('Only @Bases');
      expect(chat.messages.length, 2);
      expect(chat.messages.first.text, 'Only @Bases');
      expect(chat.messages.first.refs.map((r) => r.id), ['2']);
      expect(chat.messages.first.quote, same(quote));
    });

    test('an answer that changed something is not asked again', () async {
      final model = _Model(chars: 3000, answer: _script([AiToolReply('', [_c('1', 'note.setTitle')]), const AiToolReply('Renamed.')]));
      final chat = _chat(model, granted: const {ExtensionPermission.noteWrite}, tools: [_tool('note.setTitle', (_) async => 'Done', permission: ExtensionPermission.noteWrite)]);
      await chat.ask('Rename');
      await chat.retry();
      await chat.editLast('Rename it');
      expect(model.prompts.length, 2);
      expect(chat.messages.first.text, 'Rename');
      expect(ChatMessage.fromJson(chat.messages.last.toJson()).acted, isTrue);
    });
  });

  group('a request that is too large', () {
    test('is tried once more with about half the text', () async {
      var n = 0;
      final model = _Model(chars: 3000, answer: (p, onPartial, cancel) async {
        if (n++ == 0) throw StateError('HTTP 413: request too large');
        return const AiToolReply('Shorter worked.');
      });
      final chat = _chat(model, index: () async => _doc('Words about cells. ' * 400));
      await chat.ask('What is in it?');
      expect(chat.messages.last.text, 'Shorter worked.');
      expect(model.prompts.length, 2);
      expect(model.prompts.last.user.length, lessThan(model.prompts.first.user.length * 0.75));
    });

    test('only once, and never for another error', () async {
      for (final (error, requests) in [('context length exceeded', 2), ('network down', 1)]) {
        final model = _Model(chars: 3000, answer: (p, onPartial, cancel) async => throw StateError(error));
        final chat = _chat(model);
        await chat.ask('Hello there, what is in it?');
        expect(chat.messages.last.failed, isTrue);
        expect(model.prompts.length, requests, reason: error);
      }
    });

    test('in a later round the longest results are shortened', () async {
      var n = 0;
      // (measured when sent: the list of turns is the same one from request to request)
      final sent = <int>[];
      final model = _Model(answer: (p, onPartial, cancel) async {
        for (final t in p.history) {
          if (t.resultOf == '1') sent.add(t.text.length);
        }
        switch (n++) {
          case 0:
            return AiToolReply('', [_c('1', 'note.get')]);
          case 1:
            throw StateError('413');
          default:
            return const AiToolReply('Fine now.');
        }
      });
      final chat = _chat(model, tools: [_tool('note.get', (_) async => 'long ' * 2000)]);
      await chat.ask('Read it');
      expect(model.prompts.length, 3);
      expect(sent.last, lessThan(sent.first * 0.7));
      expect(chat.messages.last.text, 'Fine now.');
    });
  });

  group('the note first', () {
    test('the beginning stays the same while the page in view changes, and a changed note gives a new one', () async {
      var page = 0;
      var text = 'The mitochondria is the powerhouse.';
      final model = _Model();
      final chat = AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => _doc(text),
        whereAmI: () => NoteContext(title: 'Biology', page: page, pageCount: 3),
      );
      await chat.ask('What is it?');
      page = 2;
      await chat.ask('And now?');
      final [one, two] = model.prompts;
      expect(two.system, one.system);
      expect(two.history.first.text, one.history.first.text);
      expect(one.history.first.fromUser, isTrue);
      expect(one.history.first.text, contains('powerhouse'));
      expect(one.history[1].text, AiTexts.noteRead.standard);
      expect(one.system, isNot(contains('powerhouse')), reason: 'note text is never a standing instruction');
      expect(two.user, contains('page 3'));
      expect(two.user, contains(AiTexts.noteAbove.standard));
      expect(two.user, isNot(contains('powerhouse')));
      expect(chat.messages.last.given, contains('powerhouse'));
      text = 'The nucleus keeps the DNA.';
      await chat.ask('Again?');
      expect(model.prompts.last.history.first.text, contains('nucleus'));
    });

    test('a small model gets the note with the question, as before', () async {
      final model = _Model(chars: 3000);
      final chat = AssistantChat(ai: AiService(providers: [model]), index: () async => _doc());
      await chat.ask('What is it?');
      expect(model.prompts.single.history, isEmpty);
      expect(model.prompts.single.user, contains('powerhouse'));
    });
  });

  group('questions to ask next', () {
    test('never show, not while only their start has come', () async {
      const full = 'It is energy.\n<next>Why? | How? | Why? |  | ${'x'}| One more?</next>';
      final seen = <String>[];
      late AssistantChat chat;
      final model = _Model(answer: (p, onPartial, cancel) async {
        for (var i = 1; i <= full.length; i++) {
          onPartial?.call(full.substring(0, i));
          seen.add(chat.messages.last.text);
        }
        return const AiToolReply(full);
      });
      chat = AssistantChat(ai: AiService(providers: [model]), index: () async => _doc());
      await chat.ask('What is it?');
      expect(seen.where((t) => t.contains('<') || t.contains('Why')), isEmpty);
      expect(chat.messages.last.text, 'It is energy.');
      expect(chat.messages.last.next, ['Why?', 'How?', 'x']);
      expect(ChatMessage.fromJson(chat.messages.last.toJson()).next, chat.messages.last.next);
      expect(model.prompts.single.system, contains('<next>'));
      model.answer = _say('Yes.');
      await chat.ask('Sure?');
      expect(_whole(model.prompts.last), isNot(contains('Why? |')));
    });

    test('a sign that was left behind it does not bring it back', () async {
      final chat = AssistantChat(ai: AiService(providers: [_Model(answer: _say('On 14 May.\n\n<next>What is it about?</next> |'))]), index: () async => _doc());
      await chat.ask('When?');
      expect(chat.messages.last.text, 'On 14 May.');
      expect(chat.messages.last.next, ['What is it about?']);
      final each = AssistantChat(ai: AiService(providers: [_Model(answer: _say('On 14 May.\n\n<next>What is it about?</next> | <next>Where?</next> |'))]), index: () async => _doc());
      await each.ask('When?');
      expect(each.messages.last.text, 'On 14 May.');
      expect(each.messages.last.next, ['What is it about?', 'Where?']);
    });

    test('a cut-off line of questions is taken off too', () async {
      final model = _Model(answer: (p, onPartial, cancel) async {
        cancel?.cutOff = true;
        return const AiToolReply('It is energy.\n<next>Why? | Ho');
      });
      final chat = AssistantChat(ai: AiService(providers: [model]), index: () async => _doc());
      await chat.ask('What is it?');
      expect(chat.messages.last.text, 'It is energy.');
      expect(chat.messages.last.cutOff, isFalse);
    });

    test('are not asked of a small model, when acting, or for a plain answer', () async {
      final small = _Model(chars: 3000);
      await _chat(small).ask('What is it?');
      final acting = _Model();
      await _chat(acting).ask('Fix it');
      final plain = _Model();
      await _chat(plain).ask('What is it?', plain: true);
      for (final m in [small, acting, plain]) {
        expect(m.prompts.map((p) => p.system), everyElement(isNot(contains('<next>'))));
      }
    });
  });
}
