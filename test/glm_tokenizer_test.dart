import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_tokenizer.dart';

void main() {
  late GlmTokenizer tokenizer;
  setUpAll(() {
    tokenizer = GlmTokenizer.parse(File('assets/glm_ocr/vocab.txt').readAsStringSync(), File('assets/glm_ocr/merges.txt').readAsStringSync());
  });

  test('every sample of the Hugging Face tokenizer is encoded to the very same ids', () {
    final golden = jsonDecode(File('test/fixtures/glm_tok_golden.json').readAsStringSync()) as List;
    expect(golden, isNotEmpty);
    for (final e in golden) {
      expect(tokenizer.encode(e['text'] as String), (e['ids'] as List).cast<int>(), reason: 'for ${jsonEncode(e['text'])}');
    }
  });

  test('a long target is cut so that the end token still fits in 256 labels', () {
    final ids = tokenizer.encodeTarget('wort ' * 400);
    expect(ids.length, glmMaxTargetTokens);
  });

  test('empty text has no tokens', () => expect(tokenizer.encode(''), isEmpty));
}
