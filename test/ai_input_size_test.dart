import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/document_index.dart';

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
