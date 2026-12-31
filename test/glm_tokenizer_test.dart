import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/glm_tokenizer.dart';

void main() {
  late GlmTokenizer tokenizer;
  late String vocab;
  late String merges;
  setUpAll(() {
    vocab = File('test/fixtures/glm_ocr/vocab.txt').readAsStringSync();
    merges = File('test/fixtures/glm_ocr/merges.txt').readAsStringSync();
    tokenizer = GlmTokenizer.parse(vocab, merges);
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

  test('parseTokenizerJson matches parse for both list and string merges and builds vocabulary', () {
    final pieces = vocab.split('\n')..removeLast();
    final vocabMap = {for (var i = 0; i < pieces.length; i++) pieces[i]: i};
    final mergeLines = [
      for (final line in merges.split('\n'))
        if (line.isNotEmpty && !line.startsWith('#version')) line,
    ];
    final listJson = jsonEncode({
      'model': {
        'vocab': vocabMap,
        'merges': [for (final line in mergeLines) line.split(' ')],
      },
    });
    final stringJson = jsonEncode({
      'model': {
        'vocab': vocabMap,
        'merges': mergeLines,
      },
    });
    final fromList = GlmTokenizer.parseTokenizerJson(listJson);
    final fromString = GlmTokenizer.parseTokenizerJson(stringJson);
    final golden = jsonDecode(File('test/fixtures/glm_tok_golden.json').readAsStringSync()) as List;
    for (final e in golden) {
      final text = e['text'] as String;
      final expected = (e['ids'] as List).cast<int>();
      expect(fromList.encode(text), expected, reason: 'list merges for ${jsonEncode(text)}');
      expect(fromString.encode(text), expected, reason: 'string merges for ${jsonEncode(text)}');
    }

    final parsedVocab = GlmVocabulary.parseTokenizerJson(listJson);
    expect(parsedVocab.pieces, pieces);
    expect(parsedVocab.decode([5731, 16211, 596, 59253]), 'Subtraction');
  });
}
