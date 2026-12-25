import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

import 'support/fake_model.dart';

class _Secret implements SecretStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String v) async {}
  @override
  Future<void> delete() async {}
}

class _Sized extends FakeModel {
  _Sized(this.chars);
  final int chars;
  @override
  int get contextChars => chars;
}

/// What the three sizes give with [ai], and how much of it one request that writes study material takes.
Future<List<(int, int)>> _sizes(AiService ai) async => [
      for (final size in AiInputSize.values) await ai.setInputSize(size).then((_) => (ai.contextChars, ai.writeChars)),
    ];

void main() {
  test('a long text keeps its start and its end', () {
    final t = '${'a' * 1000}MIDDLE${'z' * 1000}';
    final cut = fitText(t, 600);
    expect(cut.length, lessThan(620));
    expect(cut, startsWith('aaa'));
    expect(cut, endsWith('zzz'));
    expect(cut, isNot(contains('MIDDLE')));
    expect(fitText('short', 600), 'short');
  });

  test('a request the service calls too large is recognised', () {
    expect(AiService.tooLarge(StateError('The service answered 413: Request too large for model on tokens per minute (TPM)')), isTrue);
    expect(AiService.tooLarge(StateError('The service answered 401 (is the key right?)')), isFalse);
  });

  test('the setting scales what one selection may be', () async {
    final ai = AiService(providers: []);
    expect(ai.inputSize, AiInputSize.balanced);
    final text = 'word ' * 4000;
    expect(ai.fit(text).length, lessThan(4100));
    await ai.setInputSize(AiInputSize.full);
    expect(ai.fit(text).length, greaterThan(7000));
  });

  Future<AiService> withService(String baseUrl, int tokens) async {
    final p = OpenAiProvider(secret: _Secret());
    await p.save(OpenAiConfig(baseUrl: baseUrl, model: 'm', contextTokens: tokens), '');
    return AiService(providers: [p]);
  }

  test('a service in the cloud: Balanced reads most notes whole, Compact stays small however large the model', () async {
    expect(await _sizes(await withService('https://api.example.com/v1', 128000)), [(12000, 12000), (120000, 24000), (359424, 48000)]);
    expect(await _sizes(await withService('https://api.example.com/v1', 0)), [(12000, 12000), (48000, 24000), (48000, 48000)]);
    expect(await _sizes(await withService('https://api.example.com/v1', 4096)), [(2304, 2304), (9216, 9216), (9216, 9216)]);
  });

  test('a server on this computer is given only a share in Balanced, as before', () async {
    expect(await _sizes(await withService('http://localhost:11434/v1', 32768)), [(12000, 12000), (36864, 24000), (73728, 48000)]);
    expect(await _sizes(await withService('http://localhost:11434/v1', 0)), [(12000, 12000), (24000, 24000), (48000, 48000)]);
    expect((await _sizes(await withService('http://localhost:11434/v1', 128000)))[1], (120000, 24000));
  });

  test('another model keeps its sizes, and a very large one stops at the most Balanced gives', () async {
    expect(await _sizes(AiService(providers: [_Sized(3000)])), [(1500, 1500), (3000, 3000), (3000, 3000)]);
    expect(await _sizes(AiService(providers: [_Sized(10000)])), [(2500, 2500), (6000, 6000), (10000, 10000)]);
    expect(await _sizes(AiService(providers: [_Sized(1000000)])), [(12000, 12000), (120000, 24000), (1000000, 48000)]);
  });

  test('what a task that reads all of a note takes stays bounded', () async {
    final ai = AiService(providers: [_Sized(1000000)]);
    await ai.setInputSize(AiInputSize.full);
    expect(ai.readLimit, 400000);
  });

  test('weak matches are not added to fill the room', () {
    final chunks = [
      for (var i = 0; i < 40; i++)
        DocChunk('Page ${i ~/ 10 + 1}', i ~/ 10, i == 5 || i == 6 || i == 7 ? 'entropy disorder closed box ${'x' * 200}' : i == 20 ? 'entropy mentioned once ${'y ' * 100}' : 'unrelated filler $i ${'q' * 200}'),
    ];
    final got = DocumentIndex(chunks).select('entropy disorder closed box', 5000);
    expect(got.text, contains('disorder'));
    expect(got.text.length, lessThan(3000));
  });
}
