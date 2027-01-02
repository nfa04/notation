import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/screens/settings_screen.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;
import 'package:notes/util/request_meter.dart';
import 'package:notes/util/user_message.dart' show AiServiceError;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Secret implements SecretStore {
  String? value;

  /// A keystore that cannot be written to (locked, or the platform has none).
  bool broken = false;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async {
    if (broken) throw StateError('the keystore is locked');
    value = v;
  }
  @override
  Future<void> delete() async => value = null;
}

String sse(List<String> pieces) =>
    '${[for (final p in pieces) 'data: ${jsonEncode({'choices': [{'delta': {'content': p}}]})}\n\n'].join()}data: [DONE]\n\n';

const prompt = AiPrompt(system: 'Be brief.', user: 'Summarize this.');

void main() {
  setUpAll(AppDatabase.initFfi);

  late _Secret secret;
  late List<({Uri url, Map<String, String> headers, Map<String, dynamic> body})> sent;

  OpenAiProvider make(Stream<String> Function(int call, String body) answer) {
    sent = [];
    return OpenAiProvider(
      secret: secret,
      transport: (url, headers, body, cancel) {
        sent.add((url: url, headers: headers, body: jsonDecode(body) as Map<String, dynamic>));
        return answer(sent.length, body);
      },
    );
  }

  setUp(() => secret = _Secret());

  group('tools', () {
    String delta(Map<String, Object?> d) => 'data: ${jsonEncode({'choices': [{'delta': d}]})}\n\n';
    const tools = [
      AiToolSpec('note_insertText', 'Adds text.', {'type': 'object', 'properties': {'text': {'type': 'string'}}, 'required': ['text']}),
      AiToolSpec('note_get', 'Reads the note.'),
    ];

    test('they go with the request, the calls come back in pieces, and the answers keep their form', () async {
      final p = make((_, _) => Stream.fromIterable([
            delta({'content': 'Adding it.'}),
            delta({'tool_calls': [{'index': 0, 'id': 'c1', 'function': {'name': 'note_insertText', 'arguments': '{"text":"# Gre'}}]}),
            delta({'tool_calls': [{'index': 0, 'function': {'arguments': 'ek\\n\\nhistory"}'}}]}),
            delta({'tool_calls': [{'index': 1, 'id': '', 'function': {'name': 'note_get', 'arguments': ''}, 'extra_content': {'google': {'thought_signature': 'sig'}}}]}),
            'data: [DONE]\n\n',
          ]));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'm'), 'k');
      final reply = await p.completeWithTools(
        const AiPrompt(system: 'S', user: '', history: [
          AiTurn(true, 'write it'),
          AiTurn(false, '', calls: [AiToolCall('c0', 'note_get', {}, extra: {'google': {'thought_signature': 'old'}})]),
          AiTurn(false, 'Title: x', resultOf: 'c0'),
        ]),
        tools,
      );
      expect(reply.text, 'Adding it.');
      expect(reply.calls.map((c) => '${c.id} ${c.name} ${jsonEncode(c.args)}'), ['c1 note_insertText {"text":"# Greek\\n\\nhistory"}', 'call_1 note_get {}']);
      expect(reply.calls.last.extra, {'google': {'thought_signature': 'sig'}});
      final body = sent.single.body;
      expect(body['tools'], [
        {'type': 'function', 'function': {'name': 'note_insertText', 'description': 'Adds text.', 'parameters': tools.first.parameters}},
        {'type': 'function', 'function': {'name': 'note_get', 'description': 'Reads the note.'}},
      ]);
      expect(body['messages'], [
        {'role': 'system', 'content': 'S'},
        {'role': 'user', 'content': 'write it'},
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [
            {'id': 'c0', 'type': 'function', 'function': {'name': 'note_get', 'arguments': '{}'}, 'extra_content': {'google': {'thought_signature': 'old'}}},
          ],
        },
        {'role': 'tool', 'tool_call_id': 'c0', 'content': 'Title: x'},
      ]);
    });

    test('arguments that are not JSON are kept as an error; a plain request has no tools', () async {
      final p = make((_, _) => Stream.fromIterable([
            delta({'tool_calls': [{'index': 0, 'id': 'a', 'function': {'name': 'note_insertText', 'arguments': '{"text": "cut off'}}]}),
          ]));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'm'), 'k');
      final reply = await p.completeWithTools(prompt, tools);
      expect(reply.calls.single.error, isNotNull);
      await p.complete(prompt);
      expect(sent.last.body.containsKey('tools'), isFalse);
    });

    String failed(Object? error) => 'data: ${jsonEncode({'error': error})}\n\n';
    Map<String, Object?> bad(Object? generation) => {'message': 'Tool call validation failed: attempted to call tool', 'code': 'tool_use_failed', 'failed_generation': generation, 'status_code': 400};
    Future<AiToolReply> ask(List<String> parts, {AiCancel? cancel}) async {
      final p = make((_, _) => Stream.fromIterable(parts));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.groq.com/openai/v1', model: 'm'), 'k');
      return p.completeWithTools(prompt, tools, cancel: cancel);
    }

    test('a call the service refused is passed on as it was meant', () async {
      for (final arguments in <Object?>[{'text': 'x'}, '{"text":"x"}']) {
        final reply = await ask([failed(bad(jsonEncode({'name': 'note.insertText', 'arguments': arguments})))]);
        expect(reply.calls.map((c) => '${c.name} ${jsonEncode(c.args)} ${c.error}'), ['note_insertText {"text":"x"} null']);
      }
      final unknown = await ask([failed(bad('{"name": "tasks.list", "arguments": {}}'))]);
      expect(unknown.calls.single.name, 'tasks_list', reason: 'the app knows tools it did not send, and tells the model when there is none');
      // what came of the same call in pieces is not a second one; a whole call before it stays
      final both = await ask([
        delta({'tool_calls': [{'index': 0, 'id': 'a', 'function': {'name': 'note_get', 'arguments': '{}'}}]}),
        delta({'tool_calls': [{'index': 1, 'id': 'b', 'function': {'name': 'note_insertText', 'arguments': '{"te'}}]}),
        failed(bad('{"name": "note_insertText", "arguments": {"text": "x"}}')),
      ]);
      expect(both.calls.map((c) => '${c.name} ${c.error}'), ['note_get null', 'note_insertText null']);
      expect(both.calls.map((c) => c.id).toSet(), hasLength(2));
    });

    test('the same when the whole request is refused for it, which does not mean that the model takes no tools', () async {
      final error = bad('{"name": "note_get", "arguments": {}}');
      final p = make((_, _) => Stream.error(refusal('The service answered 400: Tool call validation failed', status: 400, error: error)));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.groq.com/openai/v1', model: 'm'), 'k');
      expect((await p.completeWithTools(prompt, tools)).calls.single.name, 'note_get');
      // one that cannot be read is an empty answer, which is asked for again
      final reply = await ask([failed(bad('<function=note_get>'))]);
      expect((reply.text, reply.calls.length), ('', 0));
    });

    test('another error in the stream is said, and does not pass for an empty answer', () async {
      await expectLater(ask([failed({'message': 'The model is overloaded', 'code': 503})]), throwsA(isA<AiServiceError>().having((e) => e.status, 'status', 503).having((e) => '$e', 'text', contains('overloaded'))));
      await expectLater(ask([failed('out of memory')]), throwsA(isA<AiServiceError>().having((e) => '$e', 'text', contains('out of memory'))));
      // what was written until then stays, to be gone on with
      final cancel = AiCancel();
      final reply = await ask([delta({'content': 'Osmosis is the'}), failed({'message': 'gone'})], cancel: cancel);
      expect((reply.text, cancel.cutOff), ('Osmosis is the', true));
      // (some send the field along with nothing in it)
      expect((await ask(['data: {"error": null, "choices": [{"delta": {"content": "Fine."}}]}\n\n'])).text, 'Fine.');
    });

    test('an answer that breaks off is asked for once more, where the service says when it is at the end', () async {
      String end(String t) => 'data: ${jsonEncode({'choices': [{'delta': {'content': t}, 'finish_reason': 'stop'}]})}\n\n';
      final p = make((n, _) => n == 1 ? Stream.value(end('Whole.')) : n == 2 ? Stream.value(delta({'content': 'To find the derivative of the function \$f'})) : Stream.value(end('It is 2x.')));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'm'), 'k');
      expect((await p.completeWithTools(prompt, tools)).text, 'Whole.');
      final cancel = AiCancel();
      expect((await p.completeWithTools(prompt, tools, cancel: cancel)).text, 'It is 2x.');
      expect((sent.length, cancel.cutOff), (3, false));
      // twice: it is kept, as one that can be gone on with
      final second = make((n, _) => n == 1 ? Stream.value(end('Whole.')) : Stream.value(delta({'content': 'Half an'})));
      await second.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'm'), 'k');
      await second.completeWithTools(prompt, tools);
      final again = AiCancel();
      expect((await second.completeWithTools(prompt, tools, cancel: again)).text, 'Half an');
      expect((sent.length, again.cutOff), (3, true));
      // a service that never says it: taken as it is
      final plain = make((_, _) => Stream.value(delta({'content': 'Fine.'})));
      await plain.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'm'), '');
      await plain.completeWithTools(prompt, tools);
      expect((await plain.completeWithTools(prompt, tools)).text, 'Fine.');
      expect(sent.length, 2);
    });

    test('a server that takes no tools says so', () async {
      final p = make((_, _) => Stream.error(refusal('The service answered 400: registry.ollama.ai/library/gemma does not support tools')));
      await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'gemma'), '');
      await expectLater(p.completeWithTools(prompt, tools), throwsA(isA<ToolsNotSupported>()));
      await expectLater(p.complete(prompt), throwsStateError);
    });
  });

  test('it needs an address and a model before it is ready', () async {
    final p = make((_, _) => const Stream.empty());
    expect(p.state, ProviderState.unavailable);
    expect(p.reason, contains('model'));
    await expectLater(p.complete(prompt), throwsStateError);
    await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1/', model: 'llama3.2'), '');
    expect(p.state, ProviderState.ready);
    expect(p.config.chatUrl.toString(), 'http://localhost:11434/v1/chat/completions');
    expect(const OpenAiConfig(baseUrl: 'https://x.org/v1/chat/completions').chatUrl.path, '/v1/chat/completions');
  });

  test('it asks like OpenAI does and streams the answer', () async {
    final p = make((_, _) => Stream.fromIterable(sse(['The ', 'second law', ' holds.']).split('\n\n').map((e) => '$e\n\n')));
    await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'gpt-4o-mini'), 'sk-secret');
    final partials = <String>[];
    final answer = await p.complete(prompt, maxTokens: 100, onPartial: partials.add);
    expect(answer, 'The second law holds.');
    expect(partials.last, 'The second law holds.');
    final r = sent.single;
    expect(r.url.toString(), 'https://api.openai.com/v1/chat/completions');
    expect(r.headers['Authorization'], 'Bearer sk-secret');
    expect(r.body['model'], 'gpt-4o-mini');
    expect(r.body['stream'], true);
    expect(r.body['max_tokens'], 100);
    expect(r.body.containsKey('reasoning_effort'), isFalse);
    expect(r.body['messages'], [
      {'role': 'system', 'content': 'Be brief.'},
      {'role': 'user', 'content': 'Summarize this.'},
    ]);
  });

  test('Gemini is asked to think little, with room for its thinking on top of the answer', () async {
    final p = make((_, _) => Stream.value(sse(['Ok.'])));
    await p.save(const OpenAiConfig(baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai/', model: 'gemini-2.5-flash'), 'k');
    expect(await p.complete(prompt, maxTokens: 100), 'Ok.');
    expect(sent.single.body['reasoning_effort'], 'low');
    expect(sent.single.body['max_tokens'], greaterThan(1000));
  });

  test('a model that takes no thinking level is asked again without it, and from then on at once', () async {
    final p = make((_, body) => body.contains('reasoning_effort')
        ? Stream.error(refusal('The service answered 400: Thinking level is not supported for this model.', status: 400))
        : Stream.value(sse(['Ok.'])));
    await p.save(const OpenAiConfig(baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai/', model: 'gemma-4-31b-it'), 'k');
    expect(await p.complete(prompt), 'Ok.');
    expect(sent, hasLength(2));
    expect(await p.complete(prompt), 'Ok.');
    expect(sent, hasLength(3));
  });

  test('chunks may cut the stream anywhere, and thinking is left out', () async {
    final whole = sse(['<think>hmm</think>', 'Answer', ' here']);
    final p = make((_, _) => Stream.fromIterable([for (var i = 0; i < whole.length; i += 7) whole.substring(i, i + 7 > whole.length ? whole.length : i + 7)]));
    await p.save(const OpenAiConfig(model: 'm'), '');
    expect(await p.complete(prompt), 'Answer here');
    expect(sent.single.headers.containsKey('Authorization'), isFalse); // no key, none sent
  });

  test('the thoughts of Gemma are left out too, also while they come', () async {
    final p = make((_, _) => Stream.fromIterable(sse(['<thought>The user asks', ' for x.</thought>', 'Answer', ' here']).split('\n\n').map((e) => '$e\n\n')));
    await p.save(const OpenAiConfig(model: 'gemma'), '');
    final partials = <String>[];
    expect(await p.complete(prompt, onPartial: partials.add), 'Answer here');
    expect(partials.where((t) => t.contains('user') || t.contains('thought')), isEmpty);
  });

  test('a server that does not stream still works', () async {
    final p = make((_, _) => Stream.value(jsonEncode({'choices': [{'message': {'content': 'All at once.'}}]})));
    await p.save(const OpenAiConfig(model: 'm'), 'k');
    expect(await p.complete(prompt), 'All at once.');
  });

  test('a newer model that wants max_completion_tokens is asked again with it', () async {
    final p = make((call, _) => call == 1
        ? Stream.error(refusal("The service answered 400: Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens' instead."))
        : Stream.value(sse(['Ok.'])));
    await p.save(const OpenAiConfig(model: 'gpt-5'), 'k');
    expect(await p.complete(prompt, maxTokens: 50), 'Ok.');
    expect(sent.length, 2);
    expect(sent.last.body.containsKey('max_tokens'), isFalse);
    expect(sent.last.body['max_completion_tokens'], 50);
  });

  test('a refusal is reported with what the server said', () async {
    final p = make((_, _) => Stream.error(refusal('The service answered 401 (is the key right?): bad key')));
    await p.save(const OpenAiConfig(model: 'm'), 'k');
    await expectLater(p.complete(prompt), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('bad key'))));
  });

  test('Stop returns what there is', () async {
    final cancel = AiCancel();
    final p = make((_, _) async* {
      yield '${sse(['One ']).split('\n\n').first}\n\n';
      cancel.cancel();
      yield 'data: ${jsonEncode({'choices': [{'delta': {'content': 'two'}}]})}\n\n';
    });
    await p.save(const OpenAiConfig(model: 'm'), '');
    expect(await p.complete(prompt, cancel: cancel), 'One');
  });

  test('address and model are kept in the settings, the key in the keystore', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key LIKE 'ai_%'");
    final settings = SettingsRepository(db);
    final a = OpenAiProvider(settings: settings, secret: secret, transport: (_, _, _, _) => const Stream.empty());
    await a.save(const OpenAiConfig(baseUrl: 'http://h/v1', model: 'm1'), 'sk-1');
    expect(await settings.get('ai_openai_config'), isNot(contains('sk-1')));
    expect(secret.value, 'sk-1');
    final b = OpenAiProvider(settings: settings, secret: secret, transport: (_, _, _, _) => const Stream.empty());
    await b.load();
    expect((b.config.baseUrl, b.config.model, b.hasKey), ('http://h/v1', 'm1', true));
    await b.save(b.config, '');
    expect(secret.value, isNull);
  });

  testWidgets('settings: fill in the service, try it, and choose it', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = await tester.runAsync(() => AppDatabase.open(path: inMemoryDatabasePath));
    await tester.runAsync(() => db!.delete('settings', where: "key LIKE 'ai_%'"));
    final provider = make((_, _) => Stream.value(sse(['It works.'])));
    final ai = AiService(settings: SettingsRepository(db!), providers: [provider]);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(theme: AppTheme.inMemory(), ai: ai)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('openai-add-service')), 400, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-unavailable')), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('openai-test'))).onPressed, isNull);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('openai-save'))).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('openai-url')), 'http://localhost:1234/v1');
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'qwen');
    await tester.enterText(find.byKey(const ValueKey('openai-key')), 'sk-abc');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openai-test')));
    for (var i = 0; i < 20 && find.byKey(const ValueKey('openai-result')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('openai-result')), findsOneWidget);
    expect(find.textContaining('Connected: It works.'), findsOneWidget);
    expect(secret.value, isNull, reason: 'trying does not save');
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect(provider.config.model, 'qwen');
    expect(secret.value, 'sk-abc');
    expect(provider.state, ProviderState.ready);
    expect(find.byKey(const ValueKey('ai-unavailable')), findsNothing);
  });

  testWidgets('settings: a keystore that cannot save the key shows why instead of doing nothing', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = await tester.runAsync(() => AppDatabase.open(path: inMemoryDatabasePath));
    await tester.runAsync(() => db!.delete('settings', where: "key LIKE 'ai_%'"));
    secret.broken = true;
    final provider = make((_, _) => Stream.value(sse(['never asked'])));
    final ai = AiService(settings: SettingsRepository(db!), providers: [provider]);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(theme: AppTheme.inMemory(), ai: ai)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('openai-add-service')), 400, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('openai-url')), 'http://localhost:1234/v1');
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'qwen');
    await tester.enterText(find.byKey(const ValueKey('openai-key')), 'sk-abc');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('the keystore is locked'), findsOneWidget);
    expect(sent, isEmpty, reason: 'nothing was asked of the service');
    // and the dialog stays, with the button usable again
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('openai-save'))).onPressed, isNotNull);
  });

  testWidgets('settings: leaving the screen while the test is running does not fail', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = await tester.runAsync(() => AppDatabase.open(path: inMemoryDatabasePath));
    await tester.runAsync(() => db!.delete('settings', where: "key LIKE 'ai_%'"));
    final provider = make((_, _) => Stream.value(sse(['late answer'])));
    final ai = AiService(settings: SettingsRepository(db!), providers: [provider]);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(theme: AppTheme.inMemory(), ai: ai)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('openai-add-service')), 400, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('openai-url')), 'http://localhost:1234/v1');
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'qwen');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openai-test')));
    await tester.pumpWidget(const MaterialApp(home: Text('elsewhere')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  group('rate limits', () {
    const cfg = OpenAiConfig(baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai', model: 'm', pauseSeconds: 4);
    final ok = sse(['hi']);

    OpenAiProvider limited(List<Duration> slept, Stream<String> Function(int call) answer) {
      sent = [];
      return OpenAiProvider(
        secret: secret,
        sleep: (d) async => slept.add(d),
        transport: (url, headers, body, cancel) {
          sent.add((url: url, headers: headers, body: jsonDecode(body) as Map<String, dynamic>));
          return answer(sent.length);
        },
      );
    }

    test('the pause is saved, read back, and clamped', () {
      expect(OpenAiConfig.decode(cfg.encode()).pauseSeconds, 4);
      expect(OpenAiConfig.decode(const OpenAiConfig().encode()).pauseSeconds, 0);
      expect(OpenAiConfig.decode('{"baseUrl":"x","model":"m","pause":99999}').pauseSeconds, OpenAiConfig.maxPauseSeconds);
      expect(OpenAiConfig.decode('{"baseUrl":"x","model":"m","pause":-3}').pauseSeconds, 0);
    });

    test('requests start at least the pause apart', () async {
      final slept = <Duration>[];
      final p = limited(slept, (_) => Stream.value(ok));
      await p.save(cfg, 'k');
      await p.complete(const AiPrompt(system: 's', user: 'a'));
      expect(slept, isEmpty, reason: 'the first one starts at once');
      await p.complete(const AiPrompt(system: 's', user: 'b'));
      final total = slept.fold<Duration>(Duration.zero, (a, b) => a + b);
      expect(total, greaterThan(const Duration(seconds: 3)));
      expect(total, lessThanOrEqualTo(const Duration(seconds: 4)));
    });

    test('with no pause nothing waits', () async {
      final slept = <Duration>[];
      final p = limited(slept, (_) => Stream.value(ok));
      await p.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      await p.complete(const AiPrompt(system: 's', user: 'a'));
      await p.complete(const AiPrompt(system: 's', user: 'b'));
      expect(slept, isEmpty);
    });

    test('a 429 is tried again after the wait the service asks for, then it works', () async {
      final slept = <Duration>[];
      final p = limited(slept, (call) => call < 3 ? Stream.error(refusal('slow down', status: 429, retryAfter: const Duration(seconds: 7))) : Stream.value(ok));
      await p.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      expect(await p.complete(const AiPrompt(system: 's', user: 'a')), 'hi');
      expect(sent.length, 3);
      expect(slept.fold<Duration>(Duration.zero, (a, b) => a + b), const Duration(seconds: 15)); // 2 x (7 s + half a second)
    });

    test('without a time from the service the wait grows, and after three tries the error is shown', () async {
      final slept = <Duration>[];
      final p = limited(slept, (_) => Stream.error(refusal('The service answered 429: too many', status: 429)));
      await p.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      await expectLater(p.complete(const AiPrompt(system: 's', user: 'a')), throwsA(predicate((e) => '$e'.contains('429'))));
      expect(sent.length, 4);
      expect(slept.fold<Duration>(Duration.zero, (a, b) => a + b), const Duration(milliseconds: 35000 + 3 * 500)); // 5, 10, 20 s and half a second each
    });

    test('a wait of minutes (a daily quota) is not waited for', () async {
      final slept = <Duration>[];
      final p = limited(slept, (_) => Stream.error(refusal('quota', status: 429, retryAfter: const Duration(minutes: 20))));
      await p.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      await expectLater(p.complete(const AiPrompt(system: 's', user: 'a')), throwsA(anything));
      expect(sent.length, 1);
      expect(slept, isEmpty);
    });

    test('other errors are not tried again', () async {
      final p = limited([], (_) => Stream.error(refusal('nope', status: 401)));
      await p.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      await expectLater(p.complete(const AiPrompt(system: 's', user: 'a')), throwsA(anything));
      expect(sent.length, 1);
    });

    test('a stop ends the waiting', () async {
      final cancel = AiCancel();
      sent = [];
      final p2 = OpenAiProvider(secret: secret, sleep: (_) async => cancel.cancel(), transport: (u, h, b, c) {
        sent.add((url: u, headers: h, body: jsonDecode(b) as Map<String, dynamic>));
        return Stream.error(refusal('slow', status: 429, retryAfter: const Duration(seconds: 30)));
      });
      await p2.save(const OpenAiConfig(baseUrl: 'http://x/v1', model: 'm'), '');
      expect(await p2.complete(const AiPrompt(system: 's', user: 'a'), cancel: cancel), '');
      expect(sent.length, 1);
    });

    test('where the service says how long: the header and the words of Gemini', () {
      expect(OpenAiProvider.retryAfterOf('12', ''), const Duration(seconds: 12));
      expect(OpenAiProvider.retryAfterOf(null, '{"error":{"details":[{"retryDelay":"33s"}]}}'), const Duration(seconds: 33));
      expect(OpenAiProvider.retryAfterOf(null, 'Quota exceeded. Please retry in 12.5s.'), const Duration(milliseconds: 12500));
      expect(OpenAiProvider.retryAfterOf(null, 'nothing'), isNull);
    });
  });

  group('model list', () {
    test('lists every model of the service, sorted, and switching keeps the rest', () async {
      Uri? asked;
      final provider = OpenAiProvider(
        secret: _Secret()..value = 'k',
        get: (url, headers) async {
          asked = url;
          expect(headers['Authorization'], 'Bearer k');
          return jsonEncode({'data': [{'id': 'b-model'}, {'id': 'models/A-model'}, {'id': 'b-model'}]});
        },
      );
      await provider.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1/', model: 'x', pauseSeconds: 3), 'k');
      expect(await provider.listModels(), ['A-model', 'b-model']);
      expect(asked.toString(), 'http://localhost:11434/v1/models');
      await provider.selectModel('b-model');
      expect(provider.config.model, 'b-model');
      expect(provider.config.pauseSeconds, 3);
      expect(provider.hasKey, isTrue);
    });
  });

  test('several providers: each keeps its address, model and key; one answers', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key LIKE 'ai_%'");
    final settings = SettingsRepository(db);
    final keys = <String, _Secret>{};
    OpenAiProvider open() => OpenAiProvider(
          settings: settings,
          secret: secret,
          secretFor: (id) => keys.putIfAbsent(id, _Secret.new),
          transport: (_, _, _, _) => const Stream.empty(),
        );
    final a = open();
    await a.save(const OpenAiConfig(baseUrl: 'http://one/v1', model: 'm1'), 'k1', name: 'One');
    final two = await a.addProfile('Two');
    await a.save(const OpenAiConfig(baseUrl: 'http://two/v1', model: 'm2'), 'k2', name: 'Two');
    expect(a.profiles.map((p) => p.title), ['One', 'Two']);
    expect((a.config.model, a.activeProfile.id), ('m2', two.id));
    await a.selectProfile(OpenAiProvider.firstProfileId);
    await a.selectModel('m1b');

    final b = open();
    await b.load();
    expect((b.config.baseUrl, b.config.model, b.currentKey), ('http://one/v1', 'm1b', 'k1'));
    await b.selectProfile(two.id);
    expect((b.config.baseUrl, b.currentKey), ('http://two/v1', 'k2'));
    expect(secret.value, 'k1');
    await b.removeProfile(two.id);
    expect((b.profiles.length, b.activeProfile.id), (1, OpenAiProvider.firstProfileId));
    expect(keys[two.id]!.value, isNull);
  });

  test('the settings of before there were several become the first provider', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key LIKE 'ai_%'");
    final settings = SettingsRepository(db);
    await settings.set('ai_openai_config', const OpenAiConfig(baseUrl: 'http://old/v1', model: 'm').encode());
    secret.value = 'old-key';
    final p = OpenAiProvider(settings: settings, secret: secret);
    await p.load();
    expect((p.profiles.length, p.config.baseUrl, p.currentKey, p.activeProfile.title), (1, 'http://old/v1', 'old-key', 'old'));
  });

  group('vision / images', () {
    test('encodes AiImage attachments as OpenAI multimodal content while plain prompts stay string content', () async {
      final p = make((_, _) => Stream.fromIterable(sse(['It is a triangle.']).split('\n\n').map((e) => '$e\n\n')));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'gpt-4o'), 'k');
      expect(p.supportsImages, isTrue);

      final imgBytes = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3, 4]);
      final histBytes = Uint8List.fromList([255, 216, 255, 1, 2]);
      final answer = await p.complete(
        AiPrompt(
          system: 'Be helpful.',
          user: 'What is in this diagram?',
          images: [AiImage(imgBytes, mimeType: 'image/png', label: 'Page 1')],
          history: [
            AiTurn(true, 'Earlier diagram', images: [AiImage(histBytes, mimeType: 'image/jpeg')]),
            const AiTurn(false, 'I saw a circle.'),
          ],
        ),
      );
      expect(answer, 'It is a triangle.');

      final messages = sent.single.body['messages'] as List;
      expect(messages[0], {'role': 'system', 'content': 'Be helpful.'});
      expect(messages[1], {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Earlier diagram'},
          {'type': 'image_url', 'image_url': {'url': 'data:image/jpeg;base64,${base64Encode(histBytes)}'}},
        ],
      });
      expect(messages[2], {'role': 'assistant', 'content': 'I saw a circle.'});
      expect(messages[3], {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'What is in this diagram?'},
          {'type': 'text', 'text': '[Page 1]'},
          {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,${base64Encode(imgBytes)}'}},
        ],
      });

      await p.complete(prompt);
      final plainMessages = sent.last.body['messages'] as List;
      expect(plainMessages[1], {'role': 'user', 'content': 'Summarize this.'});
    });

    test('a 400 image refusal is retried as text only, and remembered per model until switched', () async {
      final p = make((_, body) => body.contains('image_url')
          ? Stream.error(refusal('The service answered 400: model does not support image_url input', status: 400))
          : Stream.value(sse(['Text only.'])));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'text-only'), 'k');
      final img = AiImage(Uint8List.fromList([137, 80, 78, 71]), mimeType: 'image/png');
      expect(await p.complete(AiPrompt(system: 'S', user: 'Look', images: [img])), 'Text only.');
      expect(p.supportsImages, isFalse);

      // the remembered refusal skips the picture request until the model changes
      final countBefore = sent.length;
      expect(await p.complete(AiPrompt(system: 'S', user: 'Look again', images: [img])), 'Text only.');
      expect(sent.length, countBefore + 1);

      // Switching model resets vision capability
      await p.selectModel('gpt-4o');
      expect(p.supportsImages, isTrue);
    });
  });

  group('cut-off and thinking models', () {
    test('finish_reason max_tokens sets cutOff in both streaming and non-streaming replies', () async {
      final streamP = make((_, _) => Stream.value(
            'data: ${jsonEncode({'choices': [{'delta': {'content': 'Half'}, 'finish_reason': 'max_tokens'}]})}\n\ndata: [DONE]\n\n',
          ));
      await streamP.save(const OpenAiConfig(model: 'm'), 'k');
      final c1 = AiCancel();
      expect(await streamP.complete(prompt, maxTokens: 10, cancel: c1), 'Half');
      expect(c1.cutOff, isTrue);

      final jsonP = make((_, _) => Stream.value(
            jsonEncode({'choices': [{'message': {'content': 'Half'}, 'finish_reason': 'max_tokens'}]}),
          ));
      await jsonP.save(const OpenAiConfig(model: 'm'), 'k');
      final c2 = AiCancel();
      expect(await jsonP.complete(prompt, maxTokens: 10, cancel: c2), 'Half');
      expect(c2.cutOff, isTrue);
    });

    test('non-Gemini thinking model emitting reasoning_content retries with headroom and keeps it', () async {
      final p = make((call, _) {
        if (call == 1) {
          return Stream.value(
            'data: ${jsonEncode({'choices': [{'delta': {'reasoning_content': 'thinking...'}, 'finish_reason': 'length'}]})}\n\ndata: [DONE]\n\n',
          );
        }
        return Stream.value(sse(['Complete answer.']));
      });
      await p.save(const OpenAiConfig(baseUrl: 'https://api.example.com/v1', model: 'r1'), 'k');
      final cancel = AiCancel();
      expect(await p.complete(prompt, maxTokens: 200, cancel: cancel), 'Complete answer.');
      expect(cancel.cutOff, isFalse);
      expect(sent, hasLength(2));
      expect(sent[0].body['max_tokens'], 200);
      expect(sent[0].body.containsKey('reasoning_effort'), isFalse);
      expect(sent[1].body['max_tokens'], 2248);
      expect(sent[1].body.containsKey('reasoning_effort'), isFalse);

      // Remembered for subsequent calls on the same model
      await p.complete(prompt, maxTokens: 200);
      expect(sent[2].body['max_tokens'], 2248);
    });

    test('non-Gemini thinking model emitting <think> tag retries with headroom', () async {
      final p = make((call, _) => call == 1
          ? Stream.value('data: ${jsonEncode({'choices': [{'delta': {'content': '<think>unfinished'}, 'finish_reason': 'length'}]})}\n\ndata: [DONE]\n\n')
          : Stream.value(sse(['Done.'])));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.example.com/v1', model: 'thinker'), 'k');
      expect(await p.complete(prompt, maxTokens: 100), 'Done.');
      expect(sent, hasLength(2));
      expect(sent[1].body['max_tokens'], 2148);
    });

    test('empty visible reply with finish_reason length is treated as hidden thinking and retried', () async {
      final p = make((call, _) => call == 1
          ? Stream.value(jsonEncode({'choices': [{'message': {'content': ''}, 'finish_reason': 'length'}]}))
          : Stream.value(sse(['Recovered.'])));
      await p.save(const OpenAiConfig(baseUrl: 'https://api.example.com/v1', model: 'hidden-think'), 'k');
      final cancel = AiCancel();
      expect(await p.complete(prompt, maxTokens: 150, cancel: cancel), 'Recovered.');
      expect(cancel.cutOff, isFalse);
      expect(sent, hasLength(2));
      expect(sent[1].body['max_tokens'], 2198);
    });
  });

  group('a prompt that thinking adds nothing to', () {
    const plain = AiPrompt(system: 'S', user: 'List.', noThinking: true);
    String chunk(Map<String, Object?> delta, String finish) => 'data: ${jsonEncode({'choices': [{'delta': delta, 'finish_reason': finish}]})}\n\ndata: [DONE]\n\n';
    final thought = chunk({'reasoning_content': 'Let me see...'}, 'length');
    Stream<String> refused(String level) => Stream.error(refusal('The service answered 400: reasoning_effort "$level" is not supported by this model.', status: 400));
    List<Object?> efforts() => [for (final s in sent) s.body['reasoning_effort']];

    /// Takes the levels in [takes] and refuses the others. Told nothing, it thinks its whole answer length away unless there is room.
    Future<OpenAiProvider> thinker([Set<String> takes = const {'none', 'low'}]) async {
      final p = make((_, body) {
        final request = jsonDecode(body) as Map;
        final level = request['reasoning_effort'] as String?;
        if (level == null) return Stream.value((request['max_tokens'] as int) < 1000 ? thought : sse(['Answer.']));
        return takes.contains(level) ? Stream.value(sse(['Answer.'])) : refused(level);
      });
      await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
      return p;
    }

    test('once the model is seen thinking it is asked for little, at once and from then on, each request counted once', () async {
      final p = await thinker();
      var counted = 0;
      final cancel = AiCancel();
      expect(await meteringRequests(() async => counted++, () => p.complete(plain, maxTokens: 100, cancel: cancel)), 'Answer.');
      expect(cancel.cutOff, isFalse);
      expect(efforts(), [null, 'low']);
      expect(sent[1].body['max_tokens'], 2148);
      expect(counted, 2);
      expect(await meteringRequests(() async => counted++, () => p.complete(plain)), 'Answer.');
      expect(efforts(), [null, 'low', 'low']);
      expect(counted, 3);
    });

    test('an empty answer that was all thought, streamed or as one document, is asked for again', () async {
      for (final first in [
        chunk({'reasoning': 'hm'}, 'stop'),
        jsonEncode({'choices': [{'message': {'content': ''}, 'finish_reason': 'stop'}], 'usage': {'completion_tokens_details': {'reasoning_tokens': 90}}}),
        jsonEncode({'choices': [{'message': {'content': ''}, 'finish_reason': 'length'}]}),
      ]) {
        final p = make((call, _) => Stream.value(call == 1 ? first : sse(['Answer.'])));
        await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
        expect(await p.complete(plain), 'Answer.', reason: first);
        expect(efforts(), [null, 'low'], reason: first);
      }
    });

    test('a model that thinks at length in spite of "low" is asked for "none"', () async {
      // all thought under "low": asked again
      final p = make((call, _) => Stream.value(call < 3 ? thought : sse(['Answer.'])));
      await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
      expect(await p.complete(plain), 'Answer.');
      expect(efforts(), [null, 'low', 'none']);
      await p.complete(plain);
      expect(efforts().skip(3), ['none']);
      // long thinking and an answer: it is kept, and "none" asked from the next request on
      for (final long in [
        sse(['<think>${'x' * 7000}</think>Answer.']),
        'data: ${jsonEncode({'choices': [{'delta': {'reasoning': 'x' * 7000}}]})}\n\n${sse(['Answer.'])}',
      ]) {
        final q = make((call, _) => Stream.value(call == 2 ? long : call == 1 ? thought : sse(['Answer.'])));
        await q.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
        expect(await q.complete(plain), 'Answer.');
        expect(await q.complete(plain), 'Answer.');
        expect(efforts(), [null, 'low', 'none']);
        await q.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
        await q.complete(prompt);
        await q.complete(plain);
        expect(efforts().last, isNot('none'));
      }
    });

    test('where "none" is refused "low" stays, also for a model that thinks at length', () async {
      final p = make((call, body) {
        final level = (jsonDecode(body) as Map)['reasoning_effort'];
        if (level == 'none') return refused('none');
        return Stream.value(call == 1 ? thought : sse(['<think>${'x' * 7000}</think>Answer.']));
      });
      await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
      await p.complete(plain);
      await p.complete(plain);
      await p.complete(plain);
      expect(efforts(), [null, 'low', 'none', 'low', 'low']);
    });

    test('where "low" is refused "none" is asked for, and that is remembered', () async {
      final p = await thinker(const {'none'});
      var counted = 0;
      expect(await meteringRequests(() async => counted++, () => p.complete(plain)), 'Answer.');
      expect(efforts(), [null, 'low', 'none']);
      expect(counted, 3);
      expect(await p.complete(plain), 'Answer.');
      expect(efforts(), [null, 'low', 'none', 'none']);
    });

    test('where both are refused nothing is sent, and that is remembered until the service is saved again', () async {
      final p = await thinker(const {});
      expect(await p.complete(plain), 'Answer.');
      expect(efforts(), [null, 'low', 'none', null]);
      expect(await p.complete(plain), 'Answer.');
      expect(efforts(), [null, 'low', 'none', null, null]);
      await p.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'qwen'), '');
      await p.complete(plain);
      expect(efforts().skip(5), [null, 'low', 'none', null]);
    });

    test('nothing is sent without the flag, or to a model that does not think', () async {
      final p = await thinker();
      await p.complete(prompt);
      await p.complete(prompt);
      expect(efforts(), everyElement(isNull));
      final quiet = make((_, _) => Stream.value(sse(['Answer.'])));
      await quiet.save(const OpenAiConfig(baseUrl: 'http://localhost:11434/v1', model: 'llama'), '');
      await quiet.complete(plain);
      await quiet.complete(plain);
      expect(efforts(), [null, null]);
    });

    test('the flag stays with the prompt in its copies', () {
      expect(plain.withImages(const []).noThinking, isTrue);
      expect(plain.withoutImages().noThinking, isTrue);
      expect(AiTask.conceptMerge.template.fill(const {}, noThinking: true).noThinking, isTrue);
      expect(prompt.noThinking, isFalse);
    });
  });

  group('context size', () {
    OpenAiProvider listing(List<Map<String, Object?>> models, {SettingsRepository? settings}) =>
        OpenAiProvider(settings: settings, secret: secret, get: (_, _) async => jsonEncode({'data': models}));

    test('it is read under each name a service uses; only numbers above zero', () async {
      final p = listing([
        {'id': 'router', 'context_length': 100000},
        {'id': 'served', 'context_length': 100000, 'top_provider': {'context_length': 60000}},
        {'id': 'top', 'top_provider': {'context_length': 70000}},
        {'id': 'groq', 'context_window': 131072},
        {'id': 'mistral', 'max_context_length': 32768},
        {'id': 'vllm', 'max_model_len': 8192},
        {'name': 'models/gemini', 'inputTokenLimit': 1048576},
        {'id': 'snake', 'input_token_limit': 4096},
        {'id': 'text', 'context_length': '9000'},
        {'id': 'zero', 'context_length': 0},
        {'id': 'huge', 'context_length': 999999999},
        {'id': 'none'},
      ]);
      expect(await p.listModelsAt('https://api.example.com/v1/', ''), containsAll(['router', 'gemini', 'none']));
      int of(String model) => p.contextTokensOf('https://api.example.com/v1/chat/completions', model);
      expect([for (final m in ['router', 'served', 'top', 'groq', 'mistral', 'vllm', 'gemini', 'snake', 'text', 'zero', 'huge', 'none']) of(m)],
          [100000, 60000, 70000, 131072, 32768, 8192, 1048576, 4096, 0, 0, OpenAiConfig.maxContextTokens, 0]);
      expect(p.contextTokensOf('https://other.example.com/v1', 'router'), 0);
    });

    test('it is filled in when a model is chosen or saved, kept over a restart, and never stays with another model', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings', where: "key LIKE 'ai_%'");
      final settings = SettingsRepository(db);
      final p = listing([{'id': 'big', 'context_length': 128000}, {'id': 'small', 'context_length': 4096}, {'id': 'silent'}], settings: settings);
      const base = 'https://api.example.com/v1';
      await p.save(const OpenAiConfig(baseUrl: base, model: 'big'), '');
      expect(p.config.contextTokens, 0, reason: 'no list was opened, and none is asked for on its own');
      await p.listModelsAt(base, '');
      await p.save(const OpenAiConfig(baseUrl: base, model: 'big'), '');
      expect(p.config.contextTokens, 128000);
      await p.selectModel('small');
      expect(p.config.contextTokens, 4096);
      await p.selectModel('silent');
      expect(p.config.contextTokens, 0);

      // typed by the person: stays with the same model
      await p.save(const OpenAiConfig(baseUrl: base, model: 'silent', contextTokens: 20000), '');
      await p.selectModel('silent');
      expect(p.config.contextTokens, 20000);
      final again = OpenAiProvider(settings: settings, secret: secret);
      await again.load();
      expect(again.config.contextTokens, 20000);
      await again.selectModel('other');
      expect(again.config.contextTokens, 0);
    });

    test('it is written only when known and clamped when read', () {
      expect(jsonDecode(const OpenAiConfig().encode()) as Map, isNot(contains('context')));
      expect(OpenAiConfig.decode(const OpenAiConfig(contextTokens: 5000).encode()).contextTokens, 5000);
      expect(OpenAiConfig.decode('{"context": -4}').contextTokens, 0);
      expect(OpenAiConfig.decode('{"context": 1e12}').contextTokens, OpenAiConfig.maxContextTokens);
      expect(const OpenAiConfig(model: 'a', contextTokens: 9).withModel('b').contextTokens, 0);
      expect(const OpenAiConfig(model: 'a', contextTokens: 9).withModel('b', contextTokens: 7).contextTokens, 7);
      expect(const OpenAiConfig(model: 'a', contextTokens: 9).withModel('a', contextTokens: 7).contextTokens, 9);
    });

    test('how much text the provider takes follows from it', () async {
      final p = make((_, _) => const Stream.empty());
      Future<int> chars(int tokens) async {
        await p.save(OpenAiConfig(model: 'm', contextTokens: tokens), '');
        return p.contextChars;
      }

      expect(await chars(0), 48000);
      expect(await chars(128000), (128000 - 8192) * 3);
      expect(await chars(4096), (4096 - 1024) * 3);
      expect(await chars(1000), 3500);
    });
  });
}
