import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/glm_word_bias.dart';

void main() {
  // (a small vocabulary in the byte-level form of the BPE: Ġ is a space)
  const pieces = ['ĠSub', 'tra', 'ction', 'ktion', 'k', 'Ġ', '.', 'ĠThe', 'b.', 'ion', 'ĠGr', 'Ã¶', 'ÃŁe', 'kt'];
  int id(String piece) => pieces.indexOf(piece);
  final vocabulary = GlmVocabulary(pieces);

  GlmBiasState after(GlmWordBias bias, List<String> tokens) {
    final s = bias.start();
    for (final t in tokens) {
      s.add(id(t));
    }
    return s;
  }

  test('inside a known word, only the tokens that go on with it are steered', () {
    final bias = GlmWordBias(vocabulary, ['Subtraktion'], strength: 2);
    final next = after(bias, ['ĠSub', 'tra']).next()!;
    expect(next.ids.toSet(), {id('ktion'), id('k'), id('kt')});
    expect(next.values, everyElement(2.0));
    expect(next.endBoost, 0, reason: '"Subtra" is no word: ending it is not steered');
  });

  test('a whole known word gets the end boosted; between words nothing is steered', () {
    final bias = GlmWordBias(vocabulary, ['Subtraktion', 'ab'], strength: 1.5, endBoost: 1.5);
    final done = after(bias, ['ĠSub', 'tra', 'ktion']).next()!;
    expect(done.endBoost, 1.5);
    expect(done.ids, isEmpty);
    final s = bias.start()..add(id('Ġ'));
    expect(s.next(), isNull, reason: 'between words nothing is steered');
  });

  test('a word no known word begins like is not steered', () {
    final bias = GlmWordBias(vocabulary, ['Subtraktion']);
    expect(after(bias, ['ĠThe']).next(), isNull);
    expect(after(bias, ['ĠSub', 'tra', 'ction']).next(), isNull, reason: 'Subtraction left the known words');
    expect(after(bias, ['ĠSub', 'tra', 'ktion', 'Ġ']).next(), isNull);
  });

  test('capitalised and lower-case forms are known, and letters outside ASCII go byte by byte', () {
    final bias = GlmWordBias(vocabulary, ['größe'], endBoost: 1);
    final next = after(bias, ['ĠGr', 'Ã¶']).next()!;
    expect(next.ids, [id('ÃŁe')]);
    expect(after(bias, ['ĠGr', 'Ã¶', 'ÃŁe']).next()!.endBoost, greaterThan(0));
  });

  test('wordsOf keeps words written twice, splits at marks, leaves numbers out', () {
    final words = GlmWordBias.wordsOf(['Die Größe „Größe“ und 2024, 2024 und x-Achse', 'x-Achse once']).toSet();
    expect(words, {'Größe', 'und', 'x-Achse'});
  });

  test('without an end boost, a whole known word with no way to go on is not steered', () {
    final bias = GlmWordBias(vocabulary, ['Subtraktion']);
    expect(bias.endBoost, 0);
    expect(after(bias, ['ĠSub', 'tra', 'ktion']).next(), isNull);
  });

  test('a step with too many ways to go on is not steered', () {
    final bias = GlmWordBias(vocabulary, ['Subtraktion', 'Subtrakt', 'Subtrak'], maxTokens: 1);
    expect(after(bias, ['ĠSub', 'tra']).next(), isNull);
  });
}
