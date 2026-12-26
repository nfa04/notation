import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/student_context.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/ai/tutor.dart';
import 'package:notes/ai/work_check.dart';
import 'package:notes/data/hidden_text.dart';
import 'package:notes/screens/tutor_starters.dart';
import 'package:notes/screens/tutor_wiring.dart';

/// A model that says [said] to whatever it is asked.
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized {
  _Model([this.said = 'Fine.']);
  String said;
  final prompts = <AiPrompt>[];
  @override
  int get contextChars => 6000;
  @override
  String get id => 'small';
  @override
  String get label => 'Small';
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
    return said;
  }
}

const _question = '<tool>{"name":"tutor.ask","args":{"prompt":"What do you take from both sides?","kind":"choice","options":["3","11"],"correct":1,"hint":"h","step":"s","explanation":"e"}}</tool>';

TutorDesk _desk() => TutorDesk(noteId: 'n1', load: () async => true, save: (_) async {}, log: (_) async => true);

Future<AssistantChat> _chat(_Model model, {ChatSeal? seal, String? kept, void Function(String?)? save}) async {
  final chat = AssistantChat(
    ai: AiService(providers: [model]),
    index: () async => DocumentIndex(chunkText('Page 1', 0, 'The matrix has eigenvalues 2 and 3.')),
    tutorDesk: _desk(),
    seal: seal,
    loadChat: kept == null ? null : () async => kept,
    saveChat: save == null ? null : (json) async => save(json),
  );
  addTearDown(chat.dispose);
  await chat.restoreChat();
  await pumpEventQueue();
  return chat;
}

WorkResult _result(WorkVerdict last) => WorkResult([
      const WorkLine(number: 1, page: 0, bounds: Rect.fromLTRB(1, 2, 3, 4), block: 'a', read: '2x+3=11', verdict: WorkVerdict.right),
      WorkLine(number: 2, page: 0, bounds: const Rect.fromLTRB(1, 6, 3, 8), block: 'b', read: 'x=5', verdict: last, reason: last == WorkVerdict.wrong ? 'The sum does not work out.' : '', from: last == WorkVerdict.wrong ? 1 : null),
    ], 'Looked at 2 lines.');

void main() {
  group('what the tutor is told', () {
    test('an answer given with what is known of another note is put away when that note is locked', () async {
      final locks = StreamController<void>.broadcast(sync: true);
      final locked = <String>{};
      final seal = ChatSeal(
        locks.stream,
        (messages) async => [
          for (final m in messages) (m['r'] as List?)?.any(locked.contains) ?? false ? <String, Object?>{'u': m['u'], 't': '', 'h': 'b'} : m,
        ],
        (scope) async => scope,
      );
      final chat = await _chat(_Model('Let us go over it.'), seal: seal);
      chat.studentContext = () async => (text: 'Weak: "Lecture B"', noteIds: {'b'});
      await chat.ask('Ask me');
      expect(chat.messages.last.drew, contains('b'));

      locked.add('b');
      locks.add(null);
      await pumpEventQueue();
      expect(chat.messages.last.hidden, isNotNull);
      expect(chat.messages.last.text, isEmpty);
      await locks.close();
    });

    test('without sources to choose it is the open note alone, and all of a library that keeps none', () async {
      final chat = await _chat(_Model());
      expect(await chatReads(chat, noteId: 'n1'), {'n1'});
      expect(await chatReads(chat), isNull);
    });
  });

  group('starters', () {
    const known = StudentContext(due: 3, dueHere: 1);

    testWidgets('nothing is asked until one is tapped, and the cards are only offered where the review can be opened', (tester) async {
      final model = _Model();
      final chat = (await tester.runAsync(() => _chat(model)))!;
      var reviewed = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TutorStarters(context: known, noteId: 'n1', page: 0, onPick: (s) => pickStarter(chat, s, review: () => reviewed++)),
        ),
      ));
      await tester.pumpAndSettle();
      expect(model.prompts, isEmpty);
      expect(chat.messages, isEmpty);

      await tester.tap(find.byKey(const ValueKey('tutor-starter-cards')));
      await tester.pumpAndSettle();
      expect(reviewed, 1);
      expect(chat.messages, isEmpty, reason: 'the review is no message');

      await tester.pumpWidget(MaterialApp(home: Scaffold(body: TutorStarters(context: known, noteId: 'n1', page: 0, canReview: false, onPick: (_) {}))));
      expect(find.byKey(const ValueKey('tutor-starter-cards')), findsNothing);
      expect(find.byKey(const ValueKey('tutor-starter-askPage')), findsOneWidget);
    });

    test('a question of a starter or a mark changes nothing however it reads, and keeps that when it is asked again', () async {
      final chat = await _chat(_Model());
      pickStarter(chat, const TutorStarter(TutorStarterKind.fading, 'Go over "delete everything" with me.'), review: () {});
      await pumpEventQueue();
      expect(chat.messages.first.answerOnly, isTrue);
      expect(chat.messages.last.edit, isNull);
      await chat.retry();
      expect(chat.messages.first.answerOnly, isTrue);
      expect(ChatMessage.fromJson(chat.messages.first.toJson()).answerOnly, isTrue);
    });
  });

  group('check my work in the conversation', () {
    Future<AssistantChat> checked(_Model model, WorkVerdict last, {bool mayAsk = true, void Function(String?)? save}) async {
      final chat = await _chat(model, save: save);
      chat.checker = (page, cancel) async => (result: _result(last), mayAsk: mayAsk);
      await chat.checkWork(0);
      return chat;
    }

    test('the list is there without a model, is kept and comes back, and cannot be asked again', () async {
      final model = _Model();
      String? kept;
      final chat = await checked(model, WorkVerdict.wrong, mayAsk: false, save: (j) => kept = j);
      expect(chat.messages.first.text, 'Check my work on this page');
      final answer = chat.messages.last;
      expect(answer.work!.lines.length, 2);
      expect(answer.drew, {'n1'});
      expect(chat.canReplace, isFalse);
      expect(model.prompts, isEmpty);

      await pumpEventQueue();
      final back = await _chat(model, kept: kept);
      final line = back.messages.last.work!.lines.last;
      expect((line.number, line.page, line.verdict, line.reason, line.source, line.from, line.block), (2, 0, WorkVerdict.wrong, 'The sum does not work out.', WorkSource.checker, 1, 'b'));
      expect(line.bounds, const Rect.fromLTRB(1, 6, 3, 8));
    });

    test('a conversation kept before has no list', () {
      expect(ChatMessage.fromJson(jsonDecode('{"u":false,"t":"Hi"}') as Map).work, isNull);
    });

    test('with a line wrong the tutor asks one question about it', () async {
      final model = _Model(_question);
      final chat = await checked(model, WorkVerdict.wrong);
      expect(model.prompts.single.system, contains('line 2'));
      expect(model.prompts.single.user, contains('Line 2: wrong'));
      expect(chat.messages.length, 2);
      expect(chat.messages.last.tutor!.prompt, 'What do you take from both sides?');
      expect(chat.messages.last.work, isNotNull);
    });

    test('nothing is sent when every line is right', () async {
      final model = _Model(_question);
      final chat = await checked(model, WorkVerdict.right);
      expect(model.prompts, isEmpty);
      expect(chat.messages.last.tutor, isNull);
    });

    test('Stop stops the check', () async {
      final model = _Model(_question);
      final chat = await _chat(model);
      final gate = Completer<void>();
      AiCancel? given;
      chat.checker = (page, cancel) async {
        given = cancel;
        await gate.future;
        return (result: _result(WorkVerdict.wrong), mayAsk: true);
      };
      final check = chat.checkWork(0);
      await pumpEventQueue();
      expect(chat.busy, isTrue);
      expect(chat.status, isNotEmpty);
      chat.stop();
      gate.complete();
      await check;
      expect(given!.cancelled, isTrue);
      expect(chat.busy, isFalse);
      expect(chat.messages.last.work, isNull);
      expect(model.prompts, isEmpty);
    });

    test('a check the model asks for shows its list with the answer', () async {
      final chat = await _chat(_Model('The second line is wrong.'));
      chat.studentContext = () async {
        chat.showWork(_result(WorkVerdict.wrong));
        return null;
      };
      await chat.ask('Check my work');
      expect(chat.messages.last.work, isNotNull);
      expect(chat.messages.last.drew, contains('n1'));
    });
  });
}
