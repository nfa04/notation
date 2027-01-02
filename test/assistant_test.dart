import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:notes/ai/origin.dart' show plainCitations;
import 'package:notes/ai/ai_image_util.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/ai_texts.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_lookup.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/llm/onnx_chat_provider.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/assistant_panel.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notation_content/search/search_query.dart' show InkText;
import 'package:notes/sync/caldav_service.dart' show SecretStore;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';
import 'close_editor.dart';

class _Provider extends ChangeNotifier implements TextModelProvider, ContextSized {
  _Provider({this.answer = 'It is about entropy (p. 1).', this.chars = 3000});
  final String answer;
  final int chars;
  @override
  int get contextChars => chars;
  final prompts = <AiPrompt>[];
  Completer<void>? hold;
  Object? failWith;

  /// How many answers come back with nothing in them first.
  int empty = 0;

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
    if (failWith != null) throw failWith!;
    if (empty > 0) {
      empty--;
      return '';
    }
    var shown = '';
    for (final w in answer.split(' ')) {
      if (cancel?.cancelled ?? false) break;
      shown = shown.isEmpty ? w : '$shown $w';
      onPartial?.call(shown);
      await hold?.future;
    }
    return shown;
  }
}

/// Answers the first time with the start of an answer that reached the limit, then with the rest.
class _CutProvider extends _Provider {
  var _turn = 0;
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    final n = _turn++;
    if (n == 0) {
      cancel?.cutOff = true;
      return 'The exam is on 20';
    }
    return n == 1 ? 'June in room B12.' : 'The exam is on 20 June in room B12.';
  }
}

class _VisionProvider extends _Provider implements VisionCapable, ToolCalling {
  _VisionProvider({super.answer = 'The diagram shows A -> B [Page 1].', super.chars = 48000});
  final List<AiToolReply> toolReplies = [];

  @override
  bool get supportsImages => true;

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    onPartial?.call(answer);
    return answer;
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    if (toolReplies.isNotEmpty) return toolReplies.removeAt(0);
    onPartial?.call(answer);
    return AiToolReply(answer);
  }
}

class _EmptyApi extends ExtensionApi {}

class _Secret implements SecretStore {
  @override
  Future<String?> read() async => 'k';
  @override
  Future<void> write(String v) async {}
  @override
  Future<void> delete() async {}
}

DocumentIndex longDocument() => DocumentIndex([
      for (var p = 0; p < 40; p++)
        ...chunkText('Page ${p + 1}', p, 'Filler text about nothing in particular on page ${p + 1}. ' * 6),
      ...chunkText('Page 41', 40, 'The final exam takes place on 20 June in room B12. Bring a calculator.'),
      ...chunkText('Page 42', 41, 'Entropy never decreases in an isolated system. Thermodynamics studies heat.'),
    ]);

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the document in chunks', () {
    test('text is split at paragraphs, then sentences, then words', () {
      final chunks = chunkText('Page 1', 0, 'First paragraph.\n\nSecond paragraph.\n\n${'Word ' * 300}', maxLength: 100);
      expect(chunks.first.text, 'First paragraph.\nSecond paragraph.'); // short ones share a chunk
      expect(chunks.every((c) => c.text.length <= 100 && c.where == 'Page 1' && c.page == 0), isTrue);
      expect(chunks.length, greaterThan(10)); // the long one is cut up
      expect(chunkText('x', null, '  \n\n  '), isEmpty);
      final sentences = chunkText('x', 1, 'Sentence number one is here. ' * 10, maxLength: 80);
      expect(sentences.every((c) => c.text.endsWith('.')), isTrue); // cut at the full stops
    });

    test('a document that fits is given whole, in order', () {
      final doc = DocumentIndex([
        ...chunkText('Page 1', 0, 'Alpha text.'),
        ...chunkText('Page 2', 1, 'Beta text.'),
        ...chunkText('Page 2', 1, 'More beta.\n\nEven more beta.'),
      ]);
      final e = doc.select('anything', 10000);
      expect(e.complete, isTrue);
      expect(e.text, '[Page 1]\nAlpha text.\n\n[Page 2]\nBeta text.\nMore beta.\nEven more beta.');
    });

    test('a long document gives the passages that match the question', () {
      final doc = longDocument();
      expect(doc.totalChars, greaterThan(10000));
      final e = doc.select('When is the final exam?', 2000);
      expect(e.complete, isFalse);
      expect(e.text, contains('The final exam takes place on 20 June'));
      expect(e.text, isNot(contains('Entropy never decreases')));
      expect(e.text.length, lessThan(2300));
      expect(e.pages.first, 40); // pointing at page 41
      // in document order, whatever the ranking
      final entropy = doc.select('entropy and exam', 2000);
      expect(entropy.text.indexOf('final exam'), lessThan(entropy.text.indexOf('Entropy never')));
    });

    test('word endings and other languages still find the passage, little words do not count', () {
      final doc = DocumentIndex([
        ...chunkText('Page 1', 0, 'Die Prüfungen finden im Juni statt.' * 1),
        for (var i = 0; i < 30; i++) ...chunkText('Page ${i + 2}', i + 1, 'Nichts Besonderes hier, nur Fülltext ${'x' * 60} $i'),
      ]);
      expect(doc.select('Wann ist die Prüfung?', 800).text, contains('Prüfungen finden'));
      expect(searchTerms('What is the exams of the year?'), ['exams', 'year']);
    });

    test('a question without anything to look for gets the start and a spread of the rest', () {
      final e = longDocument().select('Summarise this document', 3000);
      expect(e.complete, isFalse);
      expect(e.text, startsWith('[Page 1]'));
      expect(RegExp(r'\[Page \d+\]').allMatches(e.text).length, greaterThan(3));
      expect(e.pages, isEmpty);
    });

    test('an empty document and one passage longer than the room', () {
      expect(DocumentIndex([]).select('q', 100).complete, isTrue);
      final one = DocumentIndex([DocChunk('Page 1', 0, 'x' * 5000)]);
      expect(one.select('anything', 1000).text.length, lessThan(1300));
    });
  });

  group('what is sent', () {
    const prompt = AiPrompt(system: 'S', user: 'Q2', history: [AiTurn(true, 'Q1'), AiTurn(false, 'A1')]);

    test('the on-device format puts the history between the instructions and the question', () {
      final q3 = OnnxChatProvider.chat(prompt);
      expect(q3.fixed, '<|im_start|>system\nS<|im_end|>\n');
      expect(q3.question,
          '<|im_start|>user\nQ1<|im_end|>\n<|im_start|>assistant\nA1<|im_end|>\n<|im_start|>user\nQ2<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n');
      expect(OnnxChatProvider.chat(const AiPrompt(system: 'S', user: 'Q'), thinking: false).question,
          '<|im_start|>user\nQ<|im_end|>\n<|im_start|>assistant\n');
    });

    test('a service of the OpenAI kind gets the turns as messages', () async {
      late Map<String, dynamic> body;
      final p = OpenAiProvider(
        secret: _Secret(),
        transport: (url, headers, b, cancel) {
          body = jsonDecode(b) as Map<String, dynamic>;
          return Stream.value('data: {"choices":[{"delta":{"content":"ok"}}]}\n\ndata: [DONE]\n\n');
        },
      );
      await p.save(const OpenAiConfig(model: 'm'), 'k');
      await p.complete(prompt);
      expect(body['messages'], [
        {'role': 'system', 'content': 'S'},
        {'role': 'user', 'content': 'Q1'},
        {'role': 'assistant', 'content': 'A1'},
        {'role': 'user', 'content': 'Q2'},
      ]);
      expect(p.contextChars, greaterThan(20000));
    });

    test('a small on-device model is given little of the document', () {
      expect(OnnxChatProvider().contextChars, 3500); // before a choice: the smallest
    });
  });

  group('the conversation', () {
    late _Provider provider;
    late AssistantChat chat;

    setUp(() {
      provider = _Provider();
      chat = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
    });

    test('a question is answered from the passages, with the page', () async {
      await chat.ask('When is the final exam?');
      expect(chat.messages.map((m) => (m.fromUser, m.text)), [(true, 'When is the final exam?'), (false, 'It is about entropy (p. 1).')]);
      final sent = provider.prompts.single;
      expect(sent.system, AiTask.assistant.defaultSystem);
      expect(sent.user, contains('The final exam takes place on 20 June'));
      expect(sent.user, endsWith('Question: When is the final exam?'));
      expect(sent.history, isEmpty);
      expect(chat.messages.last.pages.first, 40);
      expect(chat.busy, isFalse);
    });

    test('an answer that comes back empty is asked for once more', () async {
      provider.empty = 1;
      await chat.ask('When is the final exam?');
      expect(chat.messages.last.failed, isFalse);
      expect(chat.messages.last.text, 'It is about entropy (p. 1).');
      expect(provider.prompts, hasLength(2));
    });

    test('the answer is checked against the passages it names', () async {
      final cited = _Provider(answer: 'The final exam takes place on 20 June [Page 41].');
      final one = AssistantChat(ai: AiService(providers: [cited]), index: () async => longDocument());
      await one.ask('When is the final exam?');
      final check = one.messages.last.check!;
      expect(check.sources.map((s) => (s.mark.mark, s.mark.page, s.supported)), [('Page 41', 40, true)]);
      // a made-up page, and a statement the page does not make
      final wrong = _Provider(answer: 'Mitochondria produce energy inside every living cell [Page 41]. See [Page 999].');
      final two = AssistantChat(ai: AiService(providers: [wrong]), index: () async => longDocument());
      await two.ask('When is the final exam?');
      final bad = two.messages.last.check!;
      expect(bad.sources.single.supported, isFalse);
      expect(bad.unknown, ['Page 999']);
      // and the model is told to name them
      expect(wrong.prompts.single.system, contains('after each statement'));
    });

    test('a statement the passage says in other words is let through once the sentence model finds the same meaning', () async {
      const answer = 'Mitochondria produce energy inside every living cell [Page 41].';
      Future<Float32List?> same(String t) async => Float32List.fromList([1, 0]);
      final kind = AssistantChat(ai: AiService(providers: [_Provider(answer: answer)]), index: () async => longDocument(), embed: same);
      await kind.ask('When is the final exam?');
      expect(kind.messages.last.check!.sources.single.supported, isTrue);
      // not when the vectors are far apart, or when there is no model
      Future<Float32List?> apart(String t) async => Float32List.fromList(t.contains('Mitochondria') ? [1, 0] : [0, 1]);
      final far = AssistantChat(ai: AiService(providers: [_Provider(answer: answer)]), index: () async => longDocument(), embed: apart);
      await far.ask('When is the final exam?');
      expect(far.messages.last.check!.sources.single.supported, isFalse);
      final none = AssistantChat(ai: AiService(providers: [_Provider(answer: answer)]), index: () async => longDocument());
      await none.ask('When is the final exam?');
      expect(none.messages.last.check!.sources.single.supported, isFalse);
    });

    test('what was said before is given along, and a short follow-up still finds the passage', () async {
      await chat.ask('When is the final exam?');
      await chat.ask('and where?');
      final sent = provider.prompts.last;
      expect([for (final t in sent.history) (t.fromUser, t.text)],
          [(true, 'When is the final exam?'), (false, 'It is about entropy (p. 1).')]);
      expect(sent.user, contains('room B12')); // "and where?" alone would find nothing
      expect(sent.user, endsWith('Question: and where?'));
    });

    test('the room depends on the provider, and the history is limited', () async {
      final big = _Provider(chars: 100000);
      final c = AssistantChat(ai: AiService(providers: [big]), index: () async => longDocument());
      await c.ask('When is the final exam?');
      // all of it fits, and goes first in the conversation
      expect(big.prompts.single.history.first.text, contains('Filler text about nothing in particular on page 2.'));

      for (var i = 0; i < 13; i++) {
        await c.ask('question $i');
      }
      expect(big.prompts.last.history.length, lessThanOrEqualTo(22)); // the note, its answer and what was said
      expect(big.prompts.last.history.first.fromUser, isTrue);
    });

    test('a failure is shown as the answer and is not sent again as history', () async {
      provider.failWith = StateError('network down');
      await chat.ask('First?');
      expect(chat.messages.last.failed, isTrue);
      expect(chat.messages.last.text, 'network down');
      provider.failWith = null;
      await chat.ask('Second?');
      expect(provider.prompts.last.history, isEmpty);
      expect(chat.messages.last.failed, isFalse);
    });

    test('stopping keeps what was written, and a new conversation starts clean', () async {
      provider.hold = Completer<void>();
      final done = chat.ask('Slow question?');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chat.busy, isTrue);
      expect(chat.messages.last.text, 'It');
      chat.stop();
      provider.hold!.complete();
      await done;
      expect(chat.busy, isFalse);
      expect(chat.messages.last.text, 'It');
      chat.clear();
      expect(chat.messages, isEmpty);
    });

    test('a document with no text says so to the model', () async {
      final empty = AssistantChat(ai: AiService(providers: [provider]), index: () async => DocumentIndex([]));
      await empty.ask('Anything?');
      expect(provider.prompts.last.user, contains('The document has no text'));
    });
  });

  group('what the assistant reads for a question', () {
    test('a page without text in a long note gives nothing, and does not fail', () {
      final long = List.filled(400, 'The table has many rows, and each of them has a key.').join('\n\n');
      final doc = DocumentIndex([...chunkText('Page 1', 0, long), ...chunkText('Page 3', 2, long)]);
      expect(doc.select('', 3000, focus: const QuestionFocus(QuestionScope.pages, [1])).text, isEmpty);
      expect(doc.select('', 3000, focus: const QuestionFocus(QuestionScope.pages, [1, 2])).text, contains('Page 3'));
    });

    test('a question names its pages, "this page" is the one looked at, a summary is about everything', () {
      expect(focusOf('Summarize page 12', pageCount: 30).pages, [11]);
      expect(focusOf('What do pages 3-5 say?', pageCount: 30).pages, [2, 3, 4]);
      expect(focusOf('Fasse Seite 7 zusammen', pageCount: 30).pages, [6]);
      expect(focusOf('Explain this page', currentPage: 4, pageCount: 30).pages, [4]);
      expect(focusOf('What is on page 99?', pageCount: 30).scope, isNot(QuestionScope.pages));
      expect(focusOf('What are the key points?').scope, QuestionScope.whole);
      expect(focusOf('Was sind die wichtigsten Punkte?').scope, QuestionScope.whole);
      expect(focusOf('When is the exam?').scope, QuestionScope.passages);
    });

    test('a passage that says it in other words is found by its vector', () {
      final doc = longDocument();
      // the question shares no word with the passage about entropy; the "sentence model" says they are close
      final vectors = [for (final c in doc.chunks) c.text.contains('Entropy') ? Float32List.fromList([1, 0]) : Float32List.fromList([0, 1])];
      final asked = Float32List.fromList([1, 0.1]);
      expect(doc.select('Why does disorder grow?', 1500).text, isNot(contains('Entropy never decreases')));
      expect(doc.withVectors(vectors).select('Why does disorder grow?', 1500, queryVector: asked).text, contains('Entropy never decreases'));
    });

    test('the model is told where the person is, what is selected, the date and what part of the note it sees', () async {
      final provider = _Provider(chars: 2000);
      final c = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => longDocument(),
        whereAmI: () => const NoteContext(title: 'Physics', page: 40, pageCount: 42, selected: 'Bring a calculator.'),
      );
      await c.ask('Explain this page');
      final user = provider.prompts.single.user;
      expect(user, contains('The note is called "Physics" and has 42 pages.'));
      expect(user, contains('The user is looking at page 41.'));
      expect(user, contains('Today is '));
      expect(user, contains('You are given page 41'));
      expect(user, contains('Selected by the user:\nBring a calculator.'));
      expect(user, contains('The final exam takes place on 20 June'));
      expect(c.messages.last.given, contains('The final exam takes place'));
    });

    test('the sentence model is asked only for passages it did not read before', () async {
      final provider = _Provider(chars: 2000);
      final read = <String>[];
      final c = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => longDocument(),
        embed: (text) async {
          read.add(text);
          return Float32List.fromList([text.contains('Entropy') || text.contains('disorder') ? 1 : 0, 1]);
        },
        keptVectors: () async => {for (final c in longDocument().chunks.take(10)) c.text: Float32List.fromList([0, 1])},
      );
      await c.ask('Why does disorder grow in a closed box?');
      final first = read.length;
      expect(first, lessThanOrEqualTo(33)); // the question and at most 32 passages
      expect(read.skip(1).toSet().intersection(longDocument().chunks.take(10).map((c) => c.text).toSet()), isEmpty); // kept ones are not read again
      await c.ask('Why does disorder grow in a closed box?');
      expect(read.skip(first + 1).toSet().intersection(read.take(first).toSet()), isEmpty);
    });

    test('an answer that was cut off can be continued in the same message, and the last question asked again', () async {
      final provider = _CutProvider();
      final c = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
      await c.ask('When is the final exam?');
      expect(c.messages.last.cutOff, isTrue);
      await c.continueAnswer();
      expect(c.messages.length, 2);
      expect(c.messages.last.text, 'The exam is on 20 June in room B12.');
      expect(c.messages.last.cutOff, isFalse);
      expect(provider.prompts.last.history.last.text, 'The exam is on 20');
      expect(provider.prompts.last.user, contains('cut off'));
      await c.retry();
      expect(c.messages.length, 2);
      expect(provider.prompts.length, 3);
    });

    test('the conversation is kept and taken up again; clearing it forgets it', () async {
      String? kept;
      AssistantChat open() => AssistantChat(
            ai: AiService(providers: [_Provider()]),
            index: () async => longDocument(),
            loadChat: () async => kept,
            saveChat: (json) async => kept = json,
          );
      final first = open();
      await first.ask('When is the final exam?');
      expect(kept, isNotNull);
      final again = open();
      await again.restoreChat();
      expect(again.messages.map((m) => m.text), ['When is the final exam?', 'It is about entropy (p. 1).']);
      expect(again.messages.last.pages, isNotEmpty);
      again.clear();
      expect(kept, isNull);
    });

    test('the sources of a kept answer are there when the conversation is taken up again', () async {
      String? kept;
      final provider = _Provider(answer: 'The final exam takes place on 20 June [Page 41].');
      AssistantChat open() => AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument(), loadChat: () async => kept, saveChat: (json) async => kept = json);
      await open().ask('When is the final exam?');
      final again = open();
      await again.restoreChat();
      final check = again.messages.last.check!;
      expect(check.sources.single.mark.page, 40);
      expect(check.sources.single.evidence.single, contains('20 June'));
      expect(check.linked, contains('(cite:1)'));
    });

    test('a note the question refers to is given whole, with its id, in both chats', () async {
      final provider = _Provider(chars: 3000);
      final c = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => longDocument(),
        lookup: NoteLookup(find: (q) async => [const NoteRef('n1', 'Chemistry')], read: (id, limit) async => 'Acids donate protons.'),
      );
      await c.ask('Compare it with @Chemistry', refs: const [NoteRef('n1', 'Chemistry')]);
      final user = provider.prompts.single.user;
      expect(user, contains('[Chemistry (id n1)]\nAcids donate protons.'));
      expect(c.messages.first.refs.single.id, 'n1');
      await c.ask('And without a note');
      expect(provider.prompts.last.user, isNot(contains('Acids donate protons.')), reason: 'only for the question that names it');
    });

    test('a request that points back is told how the latest answer begins', () async {
      final provider = _Provider(chars: 200000, answer: 'Magma rises because it is lighter than the rock.');
      final c = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
      await c.ask('How does a volcano erupt?');
      await c.ask('Tell me more about that');
      expect(provider.prompts.last.user, contains('begins: "Magma rises because'));
      await c.ask('When is the final exam?');
      expect(provider.prompts.last.user, isNot(contains('begins: "Magma')));
    });

    test('a message that answers the question of the assistant is taken as the answer to it', () async {
      final provider = _Provider(chars: 200000, answer: 'Gladly. Which event of 1789 is in your note?');
      final c = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
      await c.ask('Quiz me on 1789.');
      expect(provider.prompts.last.user, isNot(contains('Your latest answer asked')));
      await c.ask('The storming of the Bastille.');
      expect(provider.prompts.last.user, contains('Your latest answer asked the user: "Which event of 1789 is in your note?"'));
      await c.ask('Why does that matter?');
      expect(provider.prompts.last.user, isNot(contains('Your latest answer asked')));
    });

    test('a conversation that goes on: the model is told so, and an answer that is cut says so', () async {
      final provider = _Provider(chars: 200000, answer: 'word ' * 1000);
      final c = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
      await c.ask('First?');
      expect(provider.prompts.last.user, isNot(contains(AiTexts.chatAbove.standard)));
      for (final q in ['Second?', 'Third?', 'Fourth?', 'Fifth?', 'Sixth?']) {
        await c.ask(q);
      }
      expect(provider.prompts.last.user, contains(AiTexts.chatAbove.standard));
      expect(provider.prompts.last.user, endsWith('Question: Sixth?'));
      final said = [for (final t in provider.prompts.last.history.skip(2)) if (!t.fromUser) t.text];
      expect(said, hasLength(5));
      expect(said.last.length, greaterThan(4900));
      expect(said.first, endsWith(AiTexts.answerCut.standard));
      // (what is given in all stays within bounds)
      expect(said.fold<int>(0, (sum, s) => sum + s.length), lessThan(24000));
    });

    test('the newest answer is given whole in the history, older ones shortened', () async {
      final provider = _Provider(chars: 48000, answer: 'word ' * 400);
      final c = AssistantChat(ai: AiService(providers: [provider]), index: () async => longDocument());
      await c.ask('First?');
      await c.ask('Second?');
      await c.ask('Third?');
      final history = provider.prompts.last.history.skip(2).toList(); // after the note
      expect(history.last.text.length, greaterThan(1500));
      expect(history[1].text.length, greaterThan(1500)); // there was room for both
    });
  });

  testWidgets('the assistant beside a note: ask, read the answer, go to the page, add it to the note', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.title = 'Physics';
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(100, 100), initialText: 'Entropy never decreases in an isolated system.')];
      await repo.saveNote(note);
      // handwriting that was read before
      await repo.text.saveInkText(id, [const InkText(key: 'k1', page: 0, text: 'Heat flows from hot to cold.', bounds: Rect.fromLTRB(100, 300, 400, 340))], {'k1'});
      // and a formula read above it
      await repo.text.saveInkReads(id, [(key: 'f1', ids: '', text: null, latex: r'\Delta S \geq 0', place: (page: 0, top: 200.0, left: 100.0))]);
    });
    final provider = _Provider(answer: 'Entropy never decreases (p. 1).');
    final ai = AiService(providers: [provider]);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: ai)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('assistant-panel')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button'))); // the toolbar scrolls sideways
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-panel')), findsOneWidget);
    expect(find.text('Fake'), findsOneWidget); // who answers

    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'What does entropy do?');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    // (the answer has its place before it is written: whether the assistant may edit is read from the settings first)
    for (var i = 0; i < 40 && (i == 0 || find.byKey(const ValueKey('assistant-stop')).evaluate().isNotEmpty); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('assistant-stop')), findsNothing, reason: 'the answer is there');
    await tester.pumpAndSettle();
    expect(find.textContaining('Entropy never decreases'), findsWidgets); // (its citation is the small number of its source)
    expect(find.textContaining('(p. 1)'), findsNothing);
    // what the model was given: the title and the text box
    final sent = provider.prompts.single;
    expect(sent.user, contains('[Title]\nPhysics'));
    expect(sent.user, contains('[Page 1]\nEntropy never decreases in an isolated system.'));
    expect(sent.user, contains('✎ \$\\Delta S \\geq 0\$\n✎ Heat flows from hot to cold.')); // the handwriting, the formula first as it is higher up
    expect(sent.user, contains('The note is called "Physics"'));
    expect(sent.user, contains('You are given all of its text.'));
    // the answer names page 1 and the page says it: a source to go to, with no doubt
    expect(find.byKey(const ValueKey('assistant-cite-1-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-cite-doubt-1-0')), findsNothing);
    expect(find.byKey(const ValueKey('assistant-uncited-1')), findsNothing);
    // what the model read can be looked at
    await tester.tap(find.byKey(const ValueKey('assistant-given-1')));
    await tester.pumpAndSettle();
    expect((tester.widget<SelectableText>(find.byKey(const ValueKey('assistant-given-text')))).data, contains('Heat flows from hot to cold.'));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-continue')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('assistant-add-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-target-textBox')));
    await tester.pumpAndSettle();
    expect(find.text('Added to page 1'), findsOneWidget);
    final boxes = tester.widgetList<EditableText>(find.byType(EditableText)).map((e) => e.controller.text);
    // the new text box (the answer is drawn, not editable): its citation is a number that leads to the source, kept with where the text came from
    final added = boxes.where((t) => plainCitations(t) == 'Entropy never decreases [1].').toList();
    expect(added, hasLength(1));
    expect(added.single, matches(RegExp(r'\[¹\]\(ai:[^/)]+/1\)')));

    await tester.tap(find.byKey(const ValueKey('assistant-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-panel')), findsNothing);
    // the conversation is still there when it is opened again
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    expect(find.text('What does entropy do?'), findsOneWidget);
    // and it was kept for the next time the note is opened (real time for the writes to the database)
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump();
    }
    final kept = await tester.runAsync(() => repo.settings.get('assistant_chat:$id'));
    expect(kept, contains('What does entropy do?'));
    await letRead(tester, 1000); // (the record of where the added text came from is written after the save)
    await closeEditor(tester);
  });

  testWidgets('a source chip lights up the words of the passage in the note, and the assistant stays open', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(100, 100), initialText: 'Entropy never decreases in an isolated system.')];
      await repo.saveNote(note);
      await repo.text.saveInkText(id, [const InkText(key: 'k1', page: 0, text: 'Heat flows from hot to cold.', bounds: Rect.fromLTRB(100, 300, 400, 340))], {'k1'});
    });
    final provider = _Provider(answer: 'Entropy never decreases in an isolated system [Page 1]. Heat flows from hot to cold [Page 1].');
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [provider]))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'What does entropy do?');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    // (the answer has its place before it is written: whether the assistant may edit is read from the settings first)
    for (var i = 0; i < 40 && (i == 0 || find.byKey(const ValueKey('assistant-stop')).evaluate().isNotEmpty); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('assistant-stop')), findsNothing, reason: 'the answer is there');
    await tester.pumpAndSettle();
    // page 1 holds the text box and the handwriting: the first statement rests on the box, the second on handwriting read by the app
    expect(provider.prompts.single.user, contains('✎ Heat flows from hot to cold.'));
    expect(provider.prompts.single.system, contains('✎'));
    expect(find.byKey(const ValueKey('assistant-cite-1-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-cite-ink-1-0')), findsNothing); // (one chip for the page: the first statement decides)
    await tester.tap(find.byKey(const ValueKey('assistant-cite-1-0')));
    // (the database is asked first whether the passage is handwriting: that needs real time)
    for (var k = 0; k < 6; k++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect((tester.widget<TextField>(find.byKey(const ValueKey('find-field')))).controller!.text, contains(r'Entropy\s+never'));
    expect(find.byKey(const ValueKey('assistant-panel')), findsOneWidget);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  });

  testWidgets('typing @ offers notes; the picked one goes with the question', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final provider = _Provider();
    final chat = AssistantChat(
      ai: AiService(providers: [provider]),
      index: () async => longDocument(),
      lookup: NoteLookup(
        find: (q) async => [for (final t in ['Chemistry', 'Physics']) if (t.toLowerCase().contains(q.toLowerCase())) NoteRef(t.toLowerCase(), t)],
        read: (id, limit) async => 'Text of $id.',
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AssistantPanel(ai: AiService(providers: [provider]), chat: chat))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Compare with @ch');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-mention-chemistry')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-mention-physics')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('assistant-mention-chemistry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-mentions')), findsNothing);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('assistant-input'))).controller!.text, 'Compare with @Chemistry ');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    for (var i = 0; i < 20 && provider.prompts.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(provider.prompts.single.user, contains('[Chemistry (id chemistry)]\nText of chemistry.'));
  });

  testWidgets('no assistant button without an AI service', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-button')), findsNothing);
  });

  // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
  final pdfium = pdfiumLibrary();

  testWidgets('the text of every page of an imported PDF reaches the assistant', skip: !pdfium.existsSync(), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('as_');
      final doc = pw.Document();
      doc.addPage(pw.Page(build: (_) => pw.Text('Introduction to heat', style: const pw.TextStyle(fontSize: 24))));
      doc.addPage(pw.Page(build: (_) => pw.Text('The final exam is on 20 June', style: const pw.TextStyle(fontSize: 24))));
      final file = File('${dir.path}/a.pdf')..writeAsBytesSync(await doc.save());
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.pdfName = 'a.pdf';
      note.pdfPath = file.path;
      note.pdfPageCount = 2;
      await repo.saveNote(note);
    });
    addTearDown(() => deleteTree(dir));
    final provider = _Provider();
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [provider]))));
    for (var i = 0; i < 60 && find.byKey(const ValueKey('assistant-button')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300)); // (the panel slides in, from when this frame is done)
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'When is the exam?');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    for (var i = 0; i < 80 && provider.prompts.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(provider.prompts, hasLength(1));
    expect(provider.prompts.single.user, contains('[Page 1]\nIntroduction to heat'));
    expect(provider.prompts.single.user, contains('[Page 2]\nThe final exam is on 20 June'));
    await tester.pump(const Duration(milliseconds: 600));
  });

  group('vision in assistant', () {
    Uint8List smallPngBytes() {
      final image = img.Image(width: 24, height: 24);
      img.fill(image, color: img.ColorRgb8(20, 90, 200));
      return Uint8List.fromList(img.encodePng(image));
    }

    test('prepareAiImage keeps small PNGs lossless, scales/flattens big transparent images to JPEG, and handles invalid bytes', () {
      final small = smallPngBytes();
      final kept = prepareAiImage(small, label: 'Small');
      expect(kept.mimeType, 'image/png');
      expect(kept.bytes, small);
      expect(kept.label, 'Small');

      final big = img.Image(width: 2000, height: 1000, numChannels: 4);
      img.fill(big, color: img.ColorRgba8(10, 20, 30, 128));
      final resized = prepareAiImage(Uint8List.fromList(img.encodePng(big)), maxSide: 800);
      expect(resized.mimeType, 'image/jpeg');
      final decoded = img.decodeJpg(resized.bytes)!;
      expect(decoded.width, 800);
      expect(decoded.height, 400);

      final invalid = Uint8List.fromList([137, 80, 78, 71, 0, 1, 2]);
      final passthrough = prepareAiImage(invalid);
      expect(passthrough.mimeType, 'image/png');
      expect(passthrough.bytes, invalid);

      expect(
        documentImageTargets('![a](image:foo.png) text ![](https://example.com/a.png) ![b](image:foo.png) ![c](image:bar.jpg)'),
        ['image:foo.png', 'image:bar.jpg'],
      );
    });

    test('automatically attaches visual page images for vision providers even when the note has no text', () async {
      final png = smallPngBytes();
      final provider = _VisionProvider();
      final chat = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => DocumentIndex(const []),
        whereAmI: () => const NoteContext(page: 0, pageCount: 1),
        visualPages: () => const {0},
        pageImages: (page) async => [AiImage(png, mimeType: 'image/png', label: 'Page ${page + 1}')],
      );

      await chat.ask('What does the diagram show?');
      expect(provider.prompts, hasLength(1));
      expect(provider.prompts.single.images, hasLength(1));
      expect(provider.prompts.single.images.single.label, 'Page 1');
      expect(provider.prompts.single.user, isNot(contains('(The document has no text.)')));
      expect(chat.messages.last.text, 'The diagram shows A -> B [Page 1].');
      expect(chat.messages.last.pages, [0]);
      expect(chat.messages.last.check?.unknown, isEmpty);
    });

    test('note.view tool delivers requested page image in a follow-up user turn', () async {
      final png = smallPngBytes();
      final provider = _VisionProvider(chars: 48000)
        ..toolReplies.addAll([
          const AiToolReply('', [AiToolCall('c1', 'note_view', {'page': 2})]),
          const AiToolReply('Page 2 has a flowchart [Page 2].'),
        ]);
      final chat = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, 'Architecture overview on page 1.')),
        whereAmI: () => const NoteContext(page: 0, pageCount: 4),
        visualPages: () => const {1, 2, 3},
        pageImages: (page) async => [AiImage(png, mimeType: 'image/png', label: 'Page ${page + 1}')],
        agent: NoteAgent(api: _EmptyApi()),
      );

      await chat.ask('Explain the architecture');
      expect(provider.prompts, hasLength(2));
      expect(provider.prompts.first.images, isEmpty);
      final second = provider.prompts.last;
      expect(second.images, hasLength(1));
      expect(second.images.single.label, 'Page 2');
      // Tool result stays text-only; image goes on the follow-up user turn
      expect(second.history.any((t) => t.resultOf == 'c1' && t.images.isNotEmpty), isFalse);
      expect(chat.messages.last.text, 'Page 2 has a flowchart [Page 2].');
    });

    test('gracefully retries without images when provider throws ImagesNotSupported', () async {
      final png = smallPngBytes();
      final chat = AssistantChat(
        ai: AiService(providers: [_FailOnceVisionProvider(png)]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, 'Circuit diagram notes.')),
        whereAmI: () => const NoteContext(page: 0, pageCount: 1),
        visualPages: () => const {0},
        pageImages: (page) async => [AiImage(png, mimeType: 'image/png', label: 'Page ${page + 1}')],
      );

      await chat.ask('What is on this page?', images: [AiImage(png)]);
      expect(chat.messages.last.failed, isFalse);
      expect(chat.messages.last.text, 'Fallback text answer.');
    });

    testWidgets('AssistantPanel shows attach-image button for vision providers, previews thumbnails, and sends them', (tester) async {
      final png = smallPngBytes();
      final provider = _VisionProvider(answer: 'I see the blue square.');
      final ai = AiService(providers: [provider]);
      final chat = AssistantChat(
        ai: ai,
        index: () async => DocumentIndex(const []),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 700,
              child: AssistantPanel(
                ai: ai,
                chat: chat,
                onPickImages: () async => [AiImage(png, mimeType: 'image/png', label: 'diagram.png')],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assistant-attach-image')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('assistant-attach-image')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assistant-attached-images')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('assistant-send')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assistant-attached-images')), findsNothing);
      expect(provider.prompts, hasLength(1));
      expect(provider.prompts.single.images, hasLength(1));
      expect(chat.messages.first.fromUser, isTrue);
      expect(chat.messages.first.images, hasLength(1));
      expect(find.text('I see the blue square.'), findsOneWidget);
    });
  });

  group('agent cut-off continuation', () {
    test('Ask mode after a native tool call sets cutOff and continues without orphaned tool turns', () async {
      final provider = _CutToolProvider(
        first: const AiToolReply('', [AiToolCall('c1', 'note_pages', {'from': 1})]),
        second: 'The answer starts here',
        third: 'and finishes cleanly.',
      );
      final chat = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => DocumentIndex([const DocChunk('Page 1', 0, 'Some content on page 1.')]),
        agent: NoteAgent(api: _EmptyApi(), tools: const []),
      );
      await chat.ask('Summarize page 1');
      expect(chat.messages.last.cutOff, isTrue);
      expect(chat.messages.last.text, 'The answer starts here');

      await chat.continueAnswer();
      expect(chat.messages.last.cutOff, isFalse);
      expect(chat.messages.last.text, 'The answer starts here and finishes cleanly.');
      final contPrompt = provider.prompts.last;
      expect(contPrompt.history.every((t) => t.calls.isEmpty && t.resultOf == null), isTrue);
      expect(contPrompt.user, contains('cut off'));
      expect(contPrompt.history.any((t) => t.text.contains('Tool results:')), isTrue);
    });

    test('Act mode sets cutOff on a cut-off final reply and continues it', () async {
      final provider = _CutToolProvider(
        first: const AiToolReply('', [AiToolCall('c1', 'note_pages', {'from': 1})]),
        second: 'First part of act reply',
        third: 'and the rest.',
      );
      final chat = AssistantChat(
        ai: AiService(providers: [provider]),
        index: () async => DocumentIndex([const DocChunk('Page 1', 0, 'Some content on page 1.')]),
        agent: NoteAgent(api: _EmptyApi(), tools: const []),
      );
      await chat.ask('Fix page 1');
      expect(chat.messages.last.cutOff, isTrue);
      expect(chat.messages.last.text, 'First part of act reply');

      await chat.continueAnswer();
      expect(chat.messages.last.cutOff, isFalse);
      expect(chat.messages.last.text, 'First part of act reply and the rest.');
      expect(provider.prompts.last.history.every((t) => t.calls.isEmpty && t.resultOf == null), isTrue);
    });
  });
}

class _FailOnceVisionProvider extends _Provider implements VisionCapable {
  final Uint8List expectedBytes;
  _FailOnceVisionProvider(this.expectedBytes);

  @override
  bool get supportsImages => true;

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    if (prompt.images.isNotEmpty) throw ImagesNotSupported('No vision for this model');
    return 'Fallback text answer.';
  }
}

class _CutToolProvider extends _Provider implements ToolCalling {
  _CutToolProvider({required this.first, required this.second, required this.third}) : super(chars: 48000);
  final AiToolReply first;
  final String second;
  final String third;
  int _toolTurn = 0;

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    if (_toolTurn++ == 0) return first;
    cancel?.cutOff = true;
    return AiToolReply(second);
  }

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    return third;
  }
}
