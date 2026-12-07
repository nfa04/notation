// Runs the real Qwen3-0.6B through ONNX Runtime. Needs `model_int8.onnx` and
// `tokenizer.json` from onnx-community/Qwen3-0.6B-ONNX in one folder:
//   flutter test integration_test/llm_onnx_test.dart -d linux --dart-define=MODEL_DIR=/path
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/llm/llm_service.dart';
import 'package:notes/llm/onnx_qwen.dart';
import 'package:notes/llm/qwen_tokenizer.dart';

const dir = String.fromEnvironment('MODEL_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the real model writes the same titles as the reference run', (tester) async {
    final tok = QwenTokenizer.parse(File('$dir/tokenizer.json').readAsStringSync());
    final lm = OnnxQwen('$dir/model_int8.onnx');
    final stop = {tok.idOf('<|im_end|>')!, tok.idOf('<|endoftext|>')!};
    try {
      // What is checked is what the app relies on, not the exact words: a greedy run of an int8 model gives other words on other
      // processors ("Library renovation closing" on the reference run, "Library closed for renovation" on GitHub's machines;
      // "Exercise session moved to Thursday" with or without the brackets of the input), and all of those are good titles. A title is good when
      //  - it is one line of at most 8 words, without quotes around it and without an end mark (a full stop may come or go, the app takes it off),
      //  - the app would take it: LlmService's acceptTitle (mostly the input's own words, nothing invented, not a date) keeps it,
      //  - it is about the input: it holds the key words (by their first letters, so "closing" and "closed" both count),
      //  - and it does not carry the prompt (special tokens, the instructions) into the answer.
      // An empty answer, the prompt repeated, text in another language or a model that makes things up fails one of these.
      // (input, the key words a title has to hold)
      const cases = {
        'Final exam': ['final', 'exam'],
        'Exercise session moved to (Thursday)': ['exercise', 'thursday'],
        'Please note that the library will be closed for renovation': ['library', 'renovation'],
      };
      for (final e in cases.entries) {
        final watch = Stopwatch()..start();
        final (fixed, question) = LlmService.promptParts(e.key);
        final start = tok.encode(fixed);
        // the first request reads the instructions and examples, the others reuse that
        final ids = await lm.generate([...start, ...tok.encode(question)],
            sharedPrefix: start.length, maxNewTokens: 24, stop: stop);
        final answer = tok.decode(ids);
        debugPrint('"${e.key}" -> "$answer" (${watch.elapsedMilliseconds} ms, ${ids.length} tokens)');
        final title = answer.trim().replaceAll(RegExp(r'\.$'), '');
        expect(title, isNotEmpty, reason: 'the model wrote nothing for "${e.key}"');
        expect(title.contains('\n'), isFalse, reason: 'one line: "$title"');
        expect(title.split(RegExp(r'\s+')).length, lessThanOrEqualTo(8), reason: 'short: "$title"');
        expect(RegExp(r'^["“„«]|["”“»]$|[.,;:!?]$').hasMatch(title), isFalse, reason: 'no quotes or end marks: "$title"');
        expect(RegExp(r'<\||assistant|Turn the text').hasMatch(title), isFalse, reason: 'the prompt is not part of the answer: "$title"');
        expect(acceptTitle(answer, e.key), isNotNull, reason: 'the app would not take "$title" as a title of "${e.key}"');
        for (final w in e.value) {
          expect(title.toLowerCase(), contains(w.substring(0, w.length > 5 ? 5 : w.length)), reason: '"$title" is about "${e.key}"');
        }
      }
    } finally {
      await lm.close();
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
