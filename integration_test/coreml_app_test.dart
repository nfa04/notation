// The app's own CoreML path on a Mac (meant for .github/workflows/coreml-check.yml): the handwriting reader's 16-bit vision network
// through openWarmSession with its input size pinned (one CoreML session per picture width, a cache folder per width), and the formula
// encoder through openOnnxSession.
//   flutter test integration_test/coreml_app_test.dart -d macos --dart-define=MODEL_DIR=/path --dart-define=OUT=/path/app.json
// MODEL_DIR holds glm/vision-gpu.onnx (+ .data), glm/vision.onnx (the processor's file) and teller/encoder-gpu.onnx.
// Fails when CoreML does not take a model, answers far from the processor, or builds a width again that it had built (the cache); also
// runs the token picker and both readers end to end (MODEL_DIR also holds glm/text.onnx, glm/embeddings.bin and teller/decoder.onnx).
// While a test runs the app's log does not reach the job: every step is also written to OUT.progress.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:image/image.dart' as img;
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/ink_image.dart';
import 'package:notes/ink/onnx_glm_ocr.dart';
import 'package:notes/ink/onnx_texteller_model.dart';
import 'package:notes/ink/texteller_decoder.dart';
import 'package:notes/llm/onnx_session.dart';
import 'package:notes/llm/token_picker.dart';
import 'package:notes/llm/warm_session.dart';
import 'package:notation_content/models/canvas_models.dart';

const modelDir = String.fromEnvironment('MODEL_DIR');
const outFile = String.fromEnvironment('OUT');
// (the repository: the app of a macOS test does not start in it)
const repo = String.fromEnvironment('REPO', defaultValue: '.');

final _clock = Stopwatch()..start();

void say(String text) {
  final line = 'coreml-app [${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s] $text';
  debugPrint(line);
  if (outFile.isNotEmpty) File('$outFile.progress').writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
}

DrawingStroke pen(List<Offset> points) => DrawingStroke(color: const Color(0xFF000000), width: 3, points: points);

DrawingStroke word(double x0, double x1, double y) =>
    pen([for (var x = x0; x <= x1; x += 2) Offset(x, y + 9 * math.sin((x - x0) / 6) + 4.5 * math.cos((x - x0) / 2.3))]);

/// The answer's numbers, then let go of.
Future<Float32List> numbers(Map<String, OrtValue> out) async {
  try {
    final flat = await out.values.first.asFlattenedList();
    return Float32List.fromList([for (final v in flat) (v as num).toDouble()]);
  } finally {
    for (final v in out.values) {
      await v.dispose();
    }
  }
}

double relative(Float32List a, Float32List b) {
  if (a.length != b.length) return double.infinity;
  var diff = 0.0, norm = 0.0;
  for (var i = 0; i < a.length; i++) {
    diff += (a[i] - b[i]) * (a[i] - b[i]);
    norm += b[i] * b[i];
  }
  return math.sqrt(diff / math.max(norm, 1e-30));
}

/// Every file under [dir] with its size and time: a CoreML build writes new files, a load from the cache does not.
Map<String, String> snapshot(Directory dir) => {
      if (dir.existsSync())
        for (final f in dir.listSync(recursive: true).whereType<File>()) f.path: '${f.lengthSync()}@${f.lastModifiedSync().millisecondsSinceEpoch}',
    };

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('CoreML through the app: built once per width, answers like the processor', (tester) async {
    final results = <String, Object?>{};
    final failures = <String>[];
    void save() {
      if (outFile.isNotEmpty) File(outFile).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));
    }

    onnxAccelerationEnabled = true;
    say('providers: ${await onnxAvailableAccelerators()}; CoreML in use: ${await onnxUsesCoreMl()}');
    expect(await onnxUsesCoreMl(), isTrue, reason: 'this check is for a Mac (or iPad) with CoreML');

    final gpu = '$modelDir/glm/vision-gpu.onnx', standard = '$modelDir/glm/vision.onnx', teller = '$modelDir/teller/encoder-gpu.onnx';
    // lines of the three widths, drawn as the app draws them under CoreML (glmCoreMlWidths)
    final pictures = [
      await renderInkForGlmOcr([word(0, 60, 20)], rows: 10, padTo: glmCoreMlWidths),
      await renderInkForGlmOcr([word(0, 120, 20), word(140, 260, 22)], rows: 10, padTo: glmCoreMlWidths),
      await renderInkForGlmOcr([for (var i = 0; i < 5; i++) word(i * 140.0, i * 140.0 + 120, 20)], rows: 10, padTo: glmCoreMlWidths),
    ];
    expect({for (final p in pictures) p.gridWidth ~/ 2}, glmCoreMlWidths.toSet());
    String keyOf(GlmPicture p) => '${p.gridHeight}x${p.gridWidth}';
    Future<Map<String, OrtValue>> Function() inputsOf(GlmPicture p) => () async => {
          'pixel_values': await OrtValue.fromList(p.patches, [p.count, 3 * 2 * glmPatch * glmPatch]),
          'pos_ids': await int64Value(glmPatchPositions(p.gridHeight, p.gridWidth), [p.count, 2]),
        };
    say('widths: ${pictures.map(keyOf).toList()}');

    // the processor's answers of the same 16-bit file, to compare with
    final reference = <String, Float32List>{};
    final cpu = await openOnnxSession(gpu, accelerate: false);
    for (final p in pictures) {
      final given = await inputsOf(p)();
      reference[keyOf(p)] = await numbers(await cpu.run(given));
      for (final v in given.values) {
        await v.dispose();
      }
    }
    await cpu.close();
    say('processor answers ready');

    // 1. the first start: every width is built once (the processor reads meanwhile)
    var vision = await openWarmSession(gpu, accelerate: true, pin: glmVisionPin, processorPath: File(standard).existsSync() ? standard : null);
    for (final p in pictures) {
      final key = keyOf(p);
      final first = Stopwatch()..start();
      await numbers(await vision.run(inputsOf(p), key: key));
      final firstMs = first.elapsedMilliseconds;
      final building = Stopwatch()..start();
      while (!vision.ready.contains(key) && building.elapsed < const Duration(minutes: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (vision.compiling == null && !vision.ready.contains(key)) {
          await numbers(await vision.run(inputsOf(p), key: key)); // (the build ended: run again on the accelerator)
        }
      }
      final builtMs = building.elapsedMilliseconds;
      if (!vision.ready.contains(key)) {
        failures.add('$key: CoreML did not take the vision network (${onnxSessionReport['vision-gpu.onnx']})');
        continue;
      }
      final run = Stopwatch()..start();
      final answer = await numbers(await vision.run(inputsOf(p), key: key));
      final err = relative(answer, reference[key]!);
      results['vision $key first start'] = {'firstReadMs': firstMs, 'readyAfterMs': builtMs, 'runMs': run.elapsedMilliseconds, 'relativeError': err};
      say('vision $key: first read $firstMs ms (the processor while CoreML builds), CoreML ready $builtMs ms later, a run on it ${run.elapsedMilliseconds} ms, ${(err * 100).toStringAsFixed(2)} % from the processor');
      // (the network itself magnifies tiny differences, more on long lines: 5 to 17 % was measured, and the text read stays the same,
      // tool/coreml_probe/read_lines.py; this only catches a broken answer, such as the 16-bit overflow, 69 % and more)
      if (!(err < 0.30)) failures.add('vision $key: ${(err * 100).toStringAsFixed(1)} % from the processor');
      save();
    }
    await vision.close();
    say('report: ${onnxSessionReport['vision-gpu.onnx']}');

    // 2. the next start: every width comes from the cache, nothing is built again
    final caches = {for (final p in pictures) keyOf(p): Directory((await coreMlCacheFolder(gpu, fixed: {glmVisionPin.name: p.count}))!)};
    final before = {for (final e in caches.entries) e.key: snapshot(e.value)};
    vision = await openWarmSession(gpu, accelerate: true, pin: glmVisionPin, processorPath: File(standard).existsSync() ? standard : null);
    for (final p in pictures) {
      final key = keyOf(p);
      final first = Stopwatch()..start();
      await numbers(await vision.run(inputsOf(p), key: key));
      final firstMs = first.elapsedMilliseconds;
      final waiting = Stopwatch()..start();
      while (!vision.ready.contains(key) && waiting.elapsed < const Duration(minutes: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (vision.compiling == null && !vision.ready.contains(key)) await numbers(await vision.run(inputsOf(p), key: key));
      }
      final after = snapshot(caches[key]!);
      final written = {for (final e in after.entries) if (before[key]![e.key] != e.value) e.key};
      results['vision $key next start'] = {'firstReadMs': firstMs, 'readyWithinMs': waiting.elapsedMilliseconds, 'filesWritten': written.length, 'cacheFiles': after.length};
      say('vision $key next start: first read $firstMs ms, ready within ${waiting.elapsedMilliseconds} ms, ${written.length} cache files written (of ${after.length})');
      if (after.isEmpty) failures.add('vision $key: nothing in its cache folder ${caches[key]!.path}');
      if (written.isNotEmpty) failures.add('vision $key: built again at the next start (${written.take(3).join(', ')})');
      save();
    }
    await vision.close();

    // 3. the formula encoder: one size, on CoreML through openOnnxSession
    if (File(teller).existsSync()) {
      final pixels = await renderInkForTexTeller([pen([const Offset(0, 0), const Offset(30, 40)]), pen([const Offset(30, 0), const Offset(0, 40)]), pen([const Offset(50, 20), const Offset(80, 20)])]);
      Future<Map<String, OrtValue>> given() async => {'pixel_values': await OrtValue.fromList(pixels, [1, 1, texTellerImageSize, texTellerImageSize])};
      final onCpu = await openOnnxSession(teller, accelerate: false);
      final ref = await numbers(await onCpu.run(await given()));
      await onCpu.close();
      final opening = Stopwatch()..start();
      final onCoreMl = await openOnnxSession(teller);
      final openMs = opening.elapsedMilliseconds;
      final where = onnxSessionReport['encoder-gpu.onnx'];
      final answer = await numbers(await onCoreMl.run(await given()));
      await onCoreMl.close();
      final err = relative(answer, ref);
      results['formula encoder'] = {'on': where, 'openMs': openMs, 'relativeError': err};
      say('formula encoder on $where, opened in $openMs ms, ${(err * 100).toStringAsFixed(2)} % from the processor');
      if (where != 'CORE_ML') failures.add('formula encoder not on CoreML: $where');
      if (!(err < 0.05)) failures.add('formula encoder: ${(err * 100).toStringAsFixed(1)} % from the processor');
    }

    // 4. the token picker (assets/onnx/pick_token.onnx) on this platform: the same choice as the Dart loop it replaced, on scores with
    // equal best ones and on several positions
    final picker = await TokenPicker.open();
    final random = math.Random(7);
    for (final (positions, vocabulary) in [(1, 59392), (3, 15000)]) {
      final scores = Float32List.fromList([for (var i = 0; i < positions * vocabulary; i++) random.nextDouble() * 6 - 3]);
      scores[scores.length - vocabulary + 4321] = 9;
      scores[scores.length - vocabulary + 9000] = 9; // (equal: the first is taken)
      final value = await OrtValue.fromList(scores, [1, positions, vocabulary]);
      final picked = await picker.pick(value);
      await value.dispose();
      final token = lastArgMax(scores, vocabulary), logProb = lastLogProb(scores, vocabulary, token);
      say('picker [1, $positions, $vocabulary]: ${picked.token} (${picked.logProb.toStringAsFixed(5)}), Dart $token (${logProb.toStringAsFixed(5)})');
      if (picked.token != token || (picked.logProb - logProb).abs() > 1e-3) failures.add('picker [1, $positions, $vocabulary]: ${picked.token} where Dart chose $token');
    }
    await picker.close();

    // 5. the handwriting reader as the app reads, picture network on CoreML and the text part with the picker: font-drawn lines of the
    // three widths (tool/coreml_probe/lines-coreml), against what was written
    final text = '$modelDir/glm/text.onnx', table = '$modelDir/glm/embeddings.bin';
    if (File(text).existsSync() && File(table).existsSync()) {
      const linesDir = '$repo/tool/coreml_probe/lines-coreml';
      final truth = {
        for (final l in File('$linesDir/truth.tsv').readAsLinesSync().where((l) => l.contains('\t'))) l.split('\t')[0]: l.split('\t')[1],
      };
      final byWidth = <int, List<String>>{};
      final lines = <String, GlmPicture>{};
      for (final name in truth.keys.toList()..sort()) {
        final image = img.decodePng(File('$linesDir/$name').readAsBytesSync())!.convert(numChannels: 4);
        final picture = GlmPicture(glmPatches(image.getBytes(order: img.ChannelOrder.rgba), image.width, image.height), image.height ~/ glmPatch, image.width ~/ glmPatch);
        final same = byWidth.putIfAbsent(picture.gridWidth, () => []);
        if (same.length < 2) {
          same.add(name);
          lines[name] = picture;
        }
      }
      final vocabulary = GlmVocabulary.parse(File('$repo/assets/glm_ocr/vocab.txt').readAsStringSync());
      final reader = GlmOnnxReader(keepOpen: const Duration(minutes: 5));
      final reading = Stopwatch()..start();
      final read = await reader.readScored(gpu, text, table, lines.values.toList());
      await reader.close();
      var right = 0;
      final names = lines.keys.toList();
      for (var i = 0; i < names.length; i++) {
        final got = vocabulary.decode(read[i].tokens);
        final written = truth[names[i]];
        if (got == written) right++;
        say('line ${names[i]} (${lines[names[i]]!.gridWidth ~/ 2} columns): "$got" (confidence ${read[i].confidence.toStringAsFixed(3)})${got == written ? '' : ' - written: "$written"'}');
        if (!(read[i].confidence > 0 && read[i].confidence <= 1)) failures.add('line ${names[i]}: confidence ${read[i].confidence}');
      }
      results['handwriting reader'] = {'lines': names.length, 'right': right, 'ms': reading.elapsedMilliseconds, 'vision': onnxSessionReport['vision-gpu.onnx']};
      say('handwriting reader: $right of ${names.length} lines as written, ${reading.elapsedMilliseconds} ms, picture network on ${onnxSessionReport['vision-gpu.onnx']}');
      if (right < names.length - 1) failures.add('handwriting reader: only $right of ${names.length} lines as written');
    }

    // 6. the formula reader end to end (encoder on CoreML, decoder with the picker): a drawn x + 1 is read to something that ends
    final decoderFile = '$modelDir/teller/decoder.onnx';
    if (File(teller).existsSync() && File(decoderFile).existsSync()) {
      final formula = await OnnxTexTeller.open(teller, decoderFile, keepOpen: Duration.zero);
      final pixels = await renderInkForTexTeller([
        pen([const Offset(0, 0), const Offset(30, 40)]), pen([const Offset(30, 0), const Offset(0, 40)]),
        pen([const Offset(50, 20), const Offset(80, 20)]), pen([const Offset(65, 5), const Offset(65, 35)]),
        pen([const Offset(100, 5), const Offset(105, 0), const Offset(105, 40)]),
      ]);
      final r = await formula.readScored(pixels);
      say('formula reader: tokens ${r.ids}, log probability ${r.logProb.toStringAsFixed(3)}');
      results['formula reader'] = {'tokens': r.ids, 'logProb': r.logProb};
      if (r.ids.length < 3 || r.ids.last != texTellerEosToken || !r.logProb.isFinite) failures.add('formula reader: ${r.ids} (${r.logProb})');
    }
    save();
    say(failures.isEmpty ? 'all good' : 'failures: $failures');
    expect(failures, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 60)));
}
