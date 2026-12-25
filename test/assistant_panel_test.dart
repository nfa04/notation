import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notes/screens/assistant_panel.dart';

typedef _Answer = Future<AiToolReply> Function(AiPrompt prompt, void Function(String partial)? onPartial);

/// A model that takes tools, scripted: each request is answered by [answer].
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling {
  _Model({this.chars = 48000, _Answer? answer}) : answer = answer ?? _say('ok');
  final int chars;
  _Answer answer;
  final prompts = <AiPrompt>[];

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
    return (await answer(prompt, onPartial)).text;
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    prompts.add(prompt);
    return answer(prompt, onPartial);
  }
}

_Answer _say(String text) => (p, onPartial) async {
      onPartial?.call(text);
      return AiToolReply(text);
    };

/// Answers one reply after the other.
_Answer _script(List<AiToolReply> replies) => (p, onPartial) async {
      final r = replies.removeAt(0);
      if (r.text.isNotEmpty) onPartial?.call(r.text);
      return r;
    };

class _Api extends ExtensionApi {
  @override
  Future<void> setTitle(String title) async {}
}

AgentTool _tool(String name, Future<String> Function() run, {ExtensionPermission? permission}) =>
    AgentTool(name: name, usage: '$name {} : x', permission: permission, describe: (args) => AgentAction('$name ${args['k'] ?? ''}'), run: (api, args) => run());

AiToolCall _c(String id, String name, String k) => AiToolCall(id, name.replaceAll('.', '_'), {'k': k});

AssistantChat _chat(_Model model, {List<AgentTool>? tools}) {
  final chat = AssistantChat(
    ai: AiService(providers: [model]),
    index: () async => DocumentIndex(chunkText('Page 1', 0, 'The mitochondria is the powerhouse.')),
    agent: tools == null ? null : NoteAgent(api: _Api(), tools: tools),
  );
  addTearDown(chat.dispose);
  return chat;
}

Finder _key(String key) => find.byKey(ValueKey(key));

/// Lets the work go on (not pumpAndSettle: a spinner turns while it does).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _panel(WidgetTester tester, AssistantChat chat, {Size size = const Size(400, 800), double scale = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: Scaffold(body: AssistantPanel(ai: chat.ai, chat: chat, flashcards: false)),
  ));
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tap(finder);
  await _settle(tester);
}

const _quote = SelectionReading(kind: SelectionKind.documentText, text: 'the quoted words');

void main() {
  group('the work shown', () {
    testWidgets('the running step has the spinner; what only read folds into one line, what failed stays', (tester) async {
      final gate = Completer<String>();
      final model = _Model(answer: _script([
        AiToolReply('Looking it up.', [_c('1', 'note.get', 'a'), _c('2', 'note.inspect', 'b')]),
        const AiToolReply('Done.'),
      ]));
      final chat = _chat(model, tools: [_tool('note.get', () => gate.future), _tool('note.inspect', () async => throw ExtensionError('not there'))]);
      await _panel(tester, chat);
      unawaited(chat.ask('Find it'));
      await _settle(tester);
      expect(find.text('Looking it up.'), findsOneWidget);
      expect(find.text('note.get a'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget, reason: 'the step says it: no status line beside it');
      expect(_key('agent-fold-1'), findsNothing);

      gate.complete('x');
      await _settle(tester);
      expect(find.text('Looked at 1 thing'), findsOneWidget);
      expect(find.text('note.get a'), findsNothing);
      expect(find.text('Looking it up.'), findsNothing);
      expect(find.text('note.inspect b'), findsOneWidget);
      // (only read: it may be asked again)
      expect(_key('assistant-retry'), findsOneWidget);
      expect(_key('assistant-edit'), findsOneWidget);

      await _tap(tester, _key('agent-fold-1'));
      expect(find.text('note.get a'), findsOneWidget);
      expect(find.text('Looking it up.'), findsOneWidget);
      await _tap(tester, _key('agent-fold-1'));
      expect(find.text('note.get a'), findsNothing);
    });

    testWidgets('a permission card is not folded, nor what was changed; no asking again then', (tester) async {
      final model = _Model(answer: _script([
        AiToolReply('', [_c('1', 'note.get', 'a')]),
        AiToolReply('', [_c('2', 'tasks.add', 't')]),
        const AiToolReply('Renamed.'),
      ]));
      final chat = _chat(model, tools: [_tool('note.get', () async => 'x'), _tool('tasks.add', () async => 'Done', permission: ExtensionPermission.tasks)]);
      await _panel(tester, chat);
      unawaited(chat.ask('Rename it'));
      await _settle(tester);
      expect(_key('agent-allow'), findsOneWidget);
      expect(_key('agent-deny'), findsOneWidget);
      expect(find.text('tasks.add t'), findsOneWidget);

      await _tap(tester, _key('agent-allow'));
      expect(chat.busy, isFalse);
      expect(find.text('Looked at 1 thing'), findsOneWidget);
      expect(find.text('tasks.add t'), findsOneWidget);
      expect(_key('assistant-retry'), findsNothing);
      expect(_key('assistant-edit'), findsNothing);
    });
  });

  testWidgets('the questions to ask next are asked with a tap, and leave the draft', (tester) async {
    final model = _Model(answer: _say('It is energy.\n<next>Why is that? | How?</next>'));
    final chat = _chat(model);
    await _panel(tester, chat);
    unawaited(chat.ask('What is it?'));
    await _settle(tester);
    expect(_key('assistant-next-1'), findsOneWidget);

    await tester.enterText(_key('assistant-input'), 'half typed');
    model.answer = _say('Because.');
    await _tap(tester, _key('assistant-next-0'));
    expect(chat.messages[2].text, 'Why is that?');
    expect(_key('assistant-next-0'), findsNothing);
    expect(tester.widget<TextField>(_key('assistant-input')).controller!.text, 'half typed');
  });

  testWidgets('unfinished work has one button to go on with, also when the answer was cut off', (tester) async {
    final model = _Model(chars: 3000, answer: _say('All done.'));
    final chat = _chat(model);
    await _panel(tester, chat);
    chat.restoreMessages([
      ChatMessage(true, 'Do a lot'),
      ChatMessage(false, 'Half is done.')
        ..unfinished = true
        ..cutOff = true,
    ]);
    await _settle(tester);
    expect(_key('assistant-go-on'), findsOneWidget);
    expect(_key('assistant-continue'), findsNothing);
    await _tap(tester, _key('assistant-go-on'));
    expect(chat.messages.length, 4);
    expect(chat.messages[2].text, 'Go on with the rest');
    expect(_key('assistant-go-on'), findsNothing);
  });

  testWidgets('the last question is edited in place: Escape leaves it, sending keeps the quote', (tester) async {
    final model = _Model(chars: 3000);
    final chat = _chat(model);
    await _panel(tester, chat);
    unawaited(chat.ask('What is this?', quote: _quote));
    await _settle(tester);

    await _tap(tester, _key('assistant-edit'));
    expect(tester.widget<TextField>(_key('assistant-edit-input')).controller!.text, 'What is this?');
    expect(_key('assistant-edit-quote'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_key('assistant-edit-input'), findsNothing);
    expect(model.prompts.length, 1);

    await _tap(tester, _key('assistant-edit'));
    await tester.enterText(_key('assistant-edit-input'), 'What are these?');
    await _tap(tester, _key('assistant-edit-send'));
    expect(chat.messages.length, 2);
    expect(chat.messages.first.text, 'What are these?');
    expect(chat.messages.first.quote, same(_quote));
    expect(model.prompts.last.user, contains('the quoted words'));
    expect(_key('assistant-edit-input'), findsNothing);

    // (Enter sends, as in the field of the panel)
    await _tap(tester, _key('assistant-edit'));
    await tester.enterText(_key('assistant-edit-input'), 'And now?');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _settle(tester);
    expect(chat.messages.first.text, 'And now?');

    // (the conversation changes under it: it is left)
    await _tap(tester, _key('assistant-edit'));
    chat.clear();
    await _settle(tester);
    expect(_key('assistant-edit-input'), findsNothing);
  });

  testWidgets('no jump while scrolled up from what is being written; back at the bottom it is followed again', (tester) async {
    final long = 'A line of the answer.\n\n' * 60;
    var gate = Completer<void>();
    void Function(String)? write;
    final model = _Model(chars: 3000, answer: (p, onPartial) async {
      write = onPartial;
      onPartial?.call(long);
      await gate.future;
      return AiToolReply(long);
    });
    final chat = _chat(model);
    await _panel(tester, chat, size: const Size(400, 600));
    unawaited(chat.ask('Tell me everything'));
    await _settle(tester);
    ScrollPosition at() => tester.widget<ListView>(_key('assistant-messages')).controller!.position;
    Matcher atTheEnd() => closeTo(at().maxScrollExtent, 1);
    expect(at().pixels, atTheEnd());
    expect(_key('assistant-latest'), findsNothing);

    await tester.drag(_key('assistant-messages'), const Offset(0, 300));
    await _settle(tester);
    final left = at().pixels;
    expect(left, lessThan(at().maxScrollExtent - 48));
    write!('$long$long');
    await _settle(tester);
    expect(at().pixels, left);

    await _tap(tester, _key('assistant-latest'));
    expect(_key('assistant-latest'), findsNothing);
    write!('$long$long$long');
    await _settle(tester);
    expect(at().pixels, atTheEnd());

    // (scrolled up, then asked anew: followed again)
    await tester.drag(_key('assistant-messages'), const Offset(0, 300));
    await _settle(tester);
    gate.complete();
    await _settle(tester);
    gate = Completer<void>();
    unawaited(chat.ask('And more'));
    await _settle(tester);
    expect(at().pixels, atTheEnd());
    gate.complete();
    await _settle(tester);
  });

  testWidgets('the lock under the field says what the conversation may do, and is tapped to change it', (tester) async {
    final chat = _chat(_Model(), tools: const []);
    await _panel(tester, chat);
    expect(find.text('May edit this note'), findsOneWidget);
    expect(find.text('Ask, or say what to change'), findsOneWidget);
    await _tap(tester, _key('assistant-may-edit'));
    expect(chat.mayEdit, isFalse);
    expect(find.text('Only answers'), findsOneWidget);
    expect(find.text('Ask a question...'), findsOneWidget);
  });

  testWidgets('several of one kind are one card; what changed in the note is a row that can be tapped; both fit a narrow phone with large text', (tester) async {
    final model = _Model(answer: _script([
      AiToolReply('', [_c('1', 'tasks.add', 'one'), _c('2', 'tasks.add', 'two'), _c('3', 'tasks.add', 'three')]),
      const AiToolReply('', [AiToolCall('4', 'note_setTitle', {'title': 'Mitochondria and the energy of the cell'})]),
      const AiToolReply('Done both.'),
    ]));
    final chat = _chat(model, tools: [
      _tool('tasks.add', () async => 'Done', permission: ExtensionPermission.tasks),
      ...agentTools.where((t) => t.name == 'note.setTitle'),
    ]);
    final shown = <AgentStep>[];
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)), child: child!),
      home: Scaffold(body: AssistantPanel(ai: chat.ai, chat: chat, flashcards: false, onShowChange: shown.add)),
    ));
    unawaited(chat.ask('Add three tasks and retitle it'));
    await _settle(tester);
    expect(_key('agent-allow'), findsOneWidget);
    for (final row in ['tasks.add one', 'tasks.add two', 'tasks.add three']) {
      expect(find.text(row), findsOneWidget);
    }
    expect(tester.takeException(), isNull);

    await _tap(tester, _key('agent-allow'));
    expect(chat.busy, isFalse);
    expect(find.text('Reworded'), findsOneWidget);
    await _tap(tester, find.text('Reworded'));
    expect(shown.single.tool!.name, 'note.setTitle');
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing overflows on a narrow phone with large text', (tester) async {
    const long = 'What would happen to the whole cell if all of its mitochondria stopped working at once?';
    final model = _Model(answer: _script([
      AiToolReply('Looking it up in the note first.', [_c('1', 'note.get', 'a')]),
      AiToolReply('', [_c('2', 'tasks.add', 'a new title that is rather long for so narrow a screen')]),
      const AiToolReply('Renamed.'),
    ]));
    final chat = _chat(model, tools: [_tool('note.get', () async => 'x'), _tool('tasks.add', () async => 'Done', permission: ExtensionPermission.tasks)]);
    await _panel(tester, chat, size: const Size(320, 700), scale: 2);
    unawaited(chat.ask('Rename it', quote: _quote));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await _tap(tester, _key('agent-allow'));
    await _tap(tester, _key('agent-fold-1'));
    expect(tester.takeException(), isNull);

    chat.clear();
    chat.restoreMessages([
      ChatMessage(true, long)..quote = _quote,
      ChatMessage(false, 'It would run out of energy.')
        ..unfinished = true
        ..next = const [long, 'Why?'],
    ]);
    await _settle(tester);
    expect(_key('assistant-next-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.widget<ListView>(_key('assistant-messages')).controller!.jumpTo(0);
    await _settle(tester);
    await _tap(tester, _key('assistant-edit'));
    expect(tester.takeException(), isNull);
  });

  test('a failed answer with a weak fit stays failed; an old conversation keeps its fit', () {
    final kept = ChatMessage(false, 'No.', failed: true)..fit = NotesFit.weak;
    final back = ChatMessage.fromJson(kept.toJson());
    expect((back.failed, back.fit), (true, NotesFit.weak));
    final old = ChatMessage.fromJson({'u': false, 't': 'Yes.', 'f': 'nothing'});
    expect((old.failed, old.fit), (false, NotesFit.nothing));
  });
}
