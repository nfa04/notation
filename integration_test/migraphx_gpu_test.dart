// End-to-end check of the MIGraphX reliability work on a real AMD card (plugin over the method channel, the app's own WarmSession pool and
// plan folders). Skipped unless MIGRAPHX_GPU=1, so CI never runs it. Needs a runtime pack with MIGraphX selected, the GLM-OCR files (vision-gpu.onnx
// with its .data, vision.onnx, text.onnx, embeddings.bin), the TexTeller files (encoder-gpu.onnx, decoder.onnx), the benchmark lines of
// tool/handwriting_bench (DATA_DIR/lines.json, DATA_DIR/truth.json) and MathWriting inkml files. Use a COPY of the plan cache (hard links):
//   XDG_CACHE_HOME=<copy> MIGRAPHX_TRACE_COMPILE=1 flutter test integration_test/migraphx_gpu_test.dart -d linux --dart-define=MIGRAPHX_GPU=1 \
//     --dart-define=MODEL_DIR=<glm_ocr> --dart-define=TELLER_DIR=<texteller> --dart-define=DATA_DIR=<lines> --dart-define=INK_DIR=<inkml> \
//     --dart-define=CACHE_DIR=<the XDG_CACHE_HOME above> --dart-define=REPORT=<file the numbers are written to>
// SKIP_COMPILE=1 leaves out the test that makes a new plan (up to 15 minutes).
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Color;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/ink_image.dart';
import 'package:notes/ink/onnx_glm_ocr.dart';
import 'package:notes/ink/onnx_texteller_model.dart';
import 'package:notes/llm/accelerator_plans.dart';
import 'package:notes/llm/onnx_session.dart';
import 'package:notes/llm/warm_session.dart';
import 'package:notation_content/models/canvas_models.dart';

const gpuOn = String.fromEnvironment('MIGRAPHX_GPU') == '1';
const modelDir = String.fromEnvironment('MODEL_DIR');
const tellerDir = String.fromEnvironment('TELLER_DIR');
const dataDir = String.fromEnvironment('DATA_DIR');
const inkDir = String.fromEnvironment('INK_DIR');
const cacheDir = String.fromEnvironment('CACHE_DIR');
const reportFile = String.fromEnvironment('REPORT');
const skipCompile = String.fromEnvironment('SKIP_COMPILE') == '1';
const realCache = String.fromEnvironment('REAL_CACHE'); // (the user's own plan folder: checked to be untouched)

final skipAll = gpuOn ? null : 'needs MIGRAPHX_GPU=1 and a MIGraphX runtime pack';

String get visionPath => '$modelDir/vision-gpu.onnx';
String get cpuVisionPath => '$modelDir/vision.onnx';
String get textPath => '$modelDir/text.onnx';
String get embPath => '$modelDir/embeddings.bin';

IOSink? _report;
/// The process's memory: resident and anonymous parts (from /proc/self/status, in MB) and the card's translation table in use (GTT, which on an APU is system memory).
String mem() {
  var rss = '?', anon = '?', gtt = '?';
  try {
    for (final l in File('/proc/self/status').readAsLinesSync()) {
      if (l.startsWith('VmRSS:')) rss = '${int.parse(l.split(RegExp(r'\s+'))[1]) ~/ 1024}';
      if (l.startsWith('RssAnon:')) anon = '${int.parse(l.split(RegExp(r'\s+'))[1]) ~/ 1024}';
    }
    gtt = '${int.parse(File('/sys/class/drm/card1/device/mem_info_gtt_used').readAsStringSync().trim()) ~/ (1024 * 1024)}';
  } catch (_) {}
  return 'rss=$rss anon=$anon gtt=$gtt MB';
}

/// glibc's malloc_trim: gives back the free memory the allocator holds on to (a diagnosis: how much of the process's memory is only held, not in use).
String trimmed() {
  final before = mem();
  final sw = Stopwatch()..start();
  try {
    ffi.DynamicLibrary.process().lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>('malloc_trim')(0);
  } catch (e) {
    return 'malloc_trim failed: $e';
  }
  return 'malloc_trim (${sw.elapsedMilliseconds} ms): [$before] -> [${mem()}]';
}

int peakAnon = 0;
void say(String s) {
  final m = mem();
  final a = int.tryParse(RegExp(r'anon=(\d+)').firstMatch(m)?.group(1) ?? '') ?? 0;
  if (a > peakAnon) peakAnon = a;
  // (a runaway stops the test before the cap kills the process)
  if (a > 9000) throw StateError('anonymous memory $a MB: stopping before the cap. $s');
  debugPrint('MGX $s  [$m]');
  if (reportFile.isEmpty) return;
  _report ??= File(reportFile).openWrite(mode: FileMode.append);
  _report!.writeln('$s  [$m]');
}

// ---- helpers

Future<Map<String, String>> snapshot(Directory d) async {
  final out = <String, String>{};
  if (!await d.exists()) return out;
  await for (final e in d.list(recursive: true, followLinks: false)) {
    final rel = e.path.substring(d.path.length);
    final st = await e.stat();
    out[rel] = e is Directory ? 'dir' : '${st.size}:${st.modified.microsecondsSinceEpoch}';
  }
  return out;
}

String diff(Map<String, String> a, Map<String, String> b) {
  final lines = <String>[];
  for (final k in {...a.keys, ...b.keys}) {
    if (a[k] == null) {
      lines.add('+ $k (${b[k]})');
    } else if (b[k] == null) {
      lines.add('- $k');
    } else if (a[k] != b[k]) {
      lines.add('~ $k (${a[k]} -> ${b[k]})');
    }
  }
  return lines.isEmpty ? 'no change' : lines.join('; ');
}

Directory get plansRoot => Directory('${AcceleratorPlans.folder!.path}/plans');

int _distance(String a, String b) {
  var prev = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final row = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      row[j] = [prev[j] + 1, row[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce(math.min);
    }
    prev = row;
  }
  return prev.last;
}

double relError(Float32List a, Float32List b) {
  var d = 0.0, n = 0.0;
  for (var i = 0; i < a.length; i++) {
    final x = a[i].toDouble(), y = b[i].toDouble();
    d += (x - y) * (x - y);
    n += y * y;
  }
  return math.sqrt(d / (n == 0 ? 1 : n));
}

String sizeKey(GlmPicture p) => '${p.gridHeight}x${p.gridWidth}';

Future<Map<String, OrtValue>> Function() inputsOf(GlmPicture p) => () async => {
      'pixel_values': await OrtValue.fromList(p.patches, [p.count, 3 * 2 * glmPatch * glmPatch]),
      'pos_ids': await int64Value(glmPatchPositions(p.gridHeight, p.gridWidth), [p.count, 2]),
    };

bool Function(Map<String, OrtValue>) acceptOf(GlmPicture p) => (out) => glmVisionShapeOk(out.values.first.shape, p.count, p.count ~/ 4 * glmHidden);

Future<Float32List> featuresOf(WarmSession v, GlmPicture p, {bool cpu = false}) async {
  final out = await v.run(inputsOf(p), key: sizeKey(p), accept: acceptOf(p), onProcessor: cpu);
  try {
    final flat = await out.values.first.asFlattenedList();
    return flat is Float32List ? Float32List.fromList(flat) : Float32List.fromList([for (final x in flat) (x as num).toDouble()]);
  } finally {
    for (final o in out.values) {
      await o.dispose();
    }
  }
}

double median(List<int> xs) {
  final s = [...xs]..sort();
  return s[s.length ~/ 2].toDouble();
}

class Line {
  final String id, text;
  final List<DrawingStroke> strokes;
  late int natural; // (columns of 28 pixels at 10 rows, unpadded)
  Line(this.id, this.text, this.strokes);
}

class Sample {
  final String name, truth;
  final GlmPicture picture;
  final bool exact; // (the truth is the text of one natural line, so a character error rate means something)
  Sample(this.name, this.truth, this.picture, this.exact);
}

List<Line>? _lines;
Future<List<Line>> loadLines() async {
  if (_lines != null) return _lines!;
  final truth = (jsonDecode(File('$dataDir/truth.json').readAsStringSync()) as Map).cast<String, String>();
  final raw = {for (final l in jsonDecode(File('$dataDir/lines.json').readAsStringSync()) as List) (l['id'] as String): l};
  final out = <Line>[];
  for (final id in truth.keys.toList()..sort()) {
    final strokes = [
      for (final s in raw[id]['strokes'] as List)
        DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i + 1 < (s as List).length; i += 2) Offset((s[i] as num).toDouble(), (s[i + 1] as num).toDouble())]),
    ];
    final l = Line(id, truth[id]!, strokes);
    l.natural = (await renderInkForGlmOcr(strokes, rows: 10)).gridWidth ~/ 2;
    out.add(l);
  }
  return _lines = out;
}

List<DrawingStroke> joined(List<Line> lines) {
  final out = <DrawingStroke>[];
  var x = 0.0;
  for (final l in lines) {
    var minX = double.infinity, maxX = -double.infinity, minY = double.infinity;
    for (final s in l.strokes) {
      for (final p in s.points) {
        minX = math.min(minX, p.dx);
        maxX = math.max(maxX, p.dx);
        minY = math.min(minY, p.dy);
      }
    }
    for (final s in l.strokes) {
      out.add(DrawingStroke(color: s.color, width: s.width, points: [for (final p in s.points) Offset(p.dx - minX + x, p.dy - minY)]));
    }
    x += maxX - minX + 40;
  }
  return out;
}

/// Pictures of every ready size ('10x8' .. '10x384'), natural lines where some have that padded width, else lines joined to fill it.
Future<Map<String, List<Sample>>> samplesBySize() async {
  final lines = await loadLines();
  final out = <String, List<Sample>>{};
  for (final cols in const [4, 6, 8, 12, 16, 24, 32, 48, 64, 192]) {
    final key = '10x${cols * 2}';
    final list = <Sample>[];
    final fit = [for (final l in lines) if (glmPaddedColumns(l.natural) == cols) l];
    for (final l in fit.take(2)) {
      list.add(Sample(l.id, l.text, await renderInkForGlmOcr(l.strokes, rows: 10, pad: true), true));
    }
    for (var start = 0; list.length < 2 && start < lines.length; start += 7) {
      final picked = <Line>[];
      var sum = 0;
      for (var i = 0; i < lines.length; i++) {
        final l = lines[(start + i) % lines.length];
        if (sum + l.natural > cols && picked.isNotEmpty) continue;
        if (sum + l.natural > cols) continue;
        picked.add(l);
        sum += l.natural;
        if (sum >= cols * 0.75) break;
      }
      if (picked.isEmpty) picked.add(lines.reduce((a, b) => a.natural <= b.natural ? a : b)); // (nothing fits: the shortest, drawn smaller)
      final pic = await renderInkForGlmOcr(joined(picked), rows: 10, padTo: [cols]);
      assert(sizeKey(pic) == key, 'a picture of $key came out as ${sizeKey(pic)}');
      list.add(Sample('join${picked.length}@$start', picked.map((l) => l.text).join(' '), pic, false));
    }
    out[key] = list;
  }
  return out;
}

GlmVocabulary get vocabulary => GlmVocabulary.parse(File('assets/glm_ocr/vocab.txt').readAsStringSync());

GlmOnnxReader? _reader;
GlmOnnxReader get reader => _reader ??= GlmOnnxReader(keepOpen: const Duration(hours: 2));

Future<WarmSession> theVision() => reader.withVision(visionPath, (v) async => v);

final cpuTexts = <String, String>{};
final cpuMs = <String, double>{};
final cpuFormula = <String, List<int>>{};

({String label, List<DrawingStroke> strokes}) readInk(String path) {
  final text = File(path).readAsStringSync();
  final label = RegExp(r'type="normalizedLabel">(.*?)</annotation>', dotAll: true).firstMatch(text)!.group(1)!;
  final strokes = <DrawingStroke>[];
  for (final m in RegExp(r'<trace id=[^>]*>(.*?)</trace>', dotAll: true).allMatches(text)) {
    final points = [
      for (final p in m.group(1)!.split(','))
        if (p.trim().isNotEmpty) Offset(double.parse(p.trim().split(RegExp(r'\s+'))[0]), double.parse(p.trim().split(RegExp(r'\s+'))[1])),
    ];
    if (points.length >= 2) strokes.add(DrawingStroke(color: const Color(0xFF000000), width: 3, points: points));
  }
  return (label: label, strokes: strokes);
}

List<String> formulaFiles() => (Directory(inkDir).listSync().whereType<File>().map((f) => f.path).where((p) => p.endsWith('.inkml')).toList()..sort()).take(6).toList();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // (every line the app's onnx code prints gets the memory at that moment: session opens and closes)
  final plainPrint = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) => plainPrint(message != null && message.startsWith('onnx:') ? '$message  [${mem()}]' : message, wrapWidth: wrapWidth);
  const long = Timeout(Duration(minutes: 40));

  testWidgets('0 environment: the cache copy is the one the app and the plugin use', (tester) async {
    say('=== environment');
    say('XDG_CACHE_HOME=${Platform.environment['XDG_CACHE_HOME']} MIGRAPHX_TRACE_COMPILE=${Platform.environment['MIGRAPHX_TRACE_COMPILE']}');
    say('AcceleratorPlans.folder=${AcceleratorPlans.folder?.path}');
    say('accelerators=${await onnxAvailableAccelerators()} needsFixedShapes=${await onnxNeedsFixedShapes()} fp16=${await onnxPrefersFp16Files()}');
    expect(AcceleratorPlans.folder!.path, '$cacheDir/flutter_onnxruntime/migraphx');
    expect(await onnxNeedsFixedShapes(), isTrue);
    say('ready sizes: ${(await AcceleratorPlans.sizes(visionPath)).toList()..sort()}; encoder: ${await AcceleratorPlans.sizes('$tellerDir/encoder-gpu.onnx')}');
    final lines = await loadLines();
    final natural = <String, int>{};
    for (final l in lines) {
      final k = '10x${glmPaddedColumns(l.natural) * 2}';
      natural[k] = (natural[k] ?? 0) + 1;
    }
    say('the ${lines.length} benchmark lines by padded size at 10 rows: $natural');
    final by = await samplesBySize();
    say('samples: ${{for (final e in by.entries) e.key: [for (final s in e.value) '${s.name}${s.exact ? '' : '(join)'}']}}');
  }, skip: skipAll != null, timeout: long);

  testWidgets('0b processor references (acceleration off): GLM text of every sample, formulas', (tester) async {
    say('=== processor references');
    final by = await samplesBySize();
    final samples = [for (final l in by.values) ...l];
    onnxAccelerationEnabled = false;
    final cpu = GlmOnnxReader(keepOpen: Duration.zero);
    try {
      for (final key in by.keys) {
        final w = Stopwatch()..start();
        final tokens = await cpu.readScored(cpuVisionPath, textPath, embPath, [for (final s in by[key]!) s.picture]);
        for (var i = 0; i < tokens.length; i++) {
          cpuTexts['$key/${by[key]![i].name}'] = vocabulary.decode(tokens[i].tokens);
        }
        cpuMs[key] = w.elapsedMilliseconds / tokens.length;
        say('cpu $key: ${w.elapsedMilliseconds} ms for ${tokens.length} (${cpuMs[key]!.round()} ms a line)');
      }
      expect(cpuTexts.length, samples.length);
      // formulas on the processor (the 16-bit encoder on the processor: the only encoder file here)
      final teller = await OnnxTexTeller.open('$tellerDir/encoder-gpu.onnx', '$tellerDir/decoder.onnx', keepOpen: Duration.zero);
      for (final f in formulaFiles()) {
        final ink = readInk(f);
        final w = Stopwatch()..start();
        cpuFormula[f] = await teller.read(await renderInkForTexTeller(ink.strokes));
        say('cpu formula ${f.split('/').last}: ${w.elapsedMilliseconds} ms, ${cpuFormula[f]!.length} tokens');
      }
      await teller.close();
    } finally {
      await cpu.close();
      onnxAccelerationEnabled = true;
    }
  }, skip: skipAll != null, timeout: long);

  testWidgets('1 ready sizes: on the card without a compile, load time, run time, answer against the processor', (tester) async {
    say('=== 1 ready sizes');
    final before = await snapshot(plansRoot);
    final realBefore = realCache.isEmpty ? null : await snapshot(Directory(realCache));
    final by = await samplesBySize();
    final vision = await theVision();
    expect(vision.canPrepare, isTrue);
    say('key | load ms (warm) | run ms median/5 | on card | rel error vs processor(int8) | open');
    for (final key in by.keys) {
      final pic = by[key]!.first.picture;
      final w = Stopwatch()..start();
      final ok = await vision.warm(key, inputsOf(pic), accept: acceptOf(pic));
      final loadMs = w.elapsedMilliseconds;
      say('  $key warmed');
      final times = <int>[];
      Float32List? card;
      var on = true;
      for (var i = 0; i < 5; i++) {
        final r = Stopwatch()..start();
        card = await featuresOf(vision, pic);
        times.add(r.elapsedMilliseconds);
        on = on && vision.lastOnAccelerator == true;
        if (i < 2) say('  $key card run $i');
      }
      final cpu = await featuresOf(vision, pic, cpu: true);
      say('  $key processor run');
      final err = relError(card!, cpu);
      say('$key | warm=$ok load=$loadMs ms | run median=${median(times)} ms ($times) | onCard=$on | relErr=${err.toStringAsFixed(4)} | open=${vision.open}');
      expect(ok, isTrue, reason: '$key must load on the card');
      expect(on, isTrue, reason: '$key must be answered by the card');
      expect(vision.open.length, lessThanOrEqualTo(2));
    }
    final after = await snapshot(plansRoot);
    say('plan cache diff (copy): ${diff(before, after)}');
    expect(diff(before, after), 'no change', reason: 'a ready size must not compile or touch its files');
    if (realBefore != null) say('real cache diff: ${diff(realBefore, await snapshot(Directory(realCache)))}');
  }, skip: skipAll != null, timeout: long);

  testWidgets('1b the 10x12 size against the processor in 16 bit, on several pictures', (tester) async {
    say('=== 1b 10x12 and others against the 16-bit processor session');
    final by = await samplesBySize();
    final vision = await theVision();
    final cpu16 = await openOnnxSession(visionPath, accelerate: false, options: OrtSessionOptions(intraOpNumThreads: 4, interOpNumThreads: 1, useArena: false));
    try {
      for (final key in ['10x12', '10x8', '10x16', '10x24']) {
        for (final s in by[key]!) {
          final pic = s.picture;
          await vision.warm(key, inputsOf(pic), accept: acceptOf(pic));
          final card = await featuresOf(vision, pic);
          final int8 = await featuresOf(vision, pic, cpu: true);
          final ins = await inputsOf(pic)();
          Float32List? ref;
          try {
            final out = await cpu16.run(ins);
            final flat = await out.values.first.asFlattenedList();
            ref = Float32List.fromList([for (final x in flat) (x as num).toDouble()]);
            for (final o in out.values) {
              await o.dispose();
            }
          } catch (e) {
            say('  16-bit processor run failed: $e');
          } finally {
            for (final v in ins.values) {
              await v.dispose();
            }
          }
          say('$key ${s.name}: onCard=${vision.lastOnAccelerator} card-vs-int8=${relError(card, int8).toStringAsFixed(4)} ${ref == null ? '' : 'card-vs-fp16cpu=${relError(card, ref).toStringAsFixed(4)} int8-vs-fp16cpu=${relError(int8, ref).toStringAsFixed(4)}'}');
        }
      }
    } finally {
      await cpu16.close();
    }
  }, skip: skipAll != null, timeout: long);

  testWidgets('2 full GLM reading on the card against the processor', (tester) async {
    say('=== 2 full reading');
    final by = await samplesBySize();
    final vision = await theVision();
    var same = 0, total = 0, cardErr = 0, cpuErr = 0, len = 0;
    for (final key in by.keys) {
      final samples = by[key]!;
      await vision.warm(key, inputsOf(samples.first.picture), accept: acceptOf(samples.first.picture));
      final w = Stopwatch()..start();
      final got = await reader.readScored(visionPath, textPath, embPath, [for (final s in samples) s.picture]);
      final ms = w.elapsedMilliseconds;
      for (var i = 0; i < samples.length; i++) {
        final text = vocabulary.decode(got[i].tokens), c = cpuTexts['$key/${samples[i].name}']!;
        total++;
        if (text == c) same++;
        if (samples[i].exact) {
          cardErr += _distance(samples[i].truth, text);
          cpuErr += _distance(samples[i].truth, c);
          len += samples[i].truth.length;
        }
        say('$key ${samples[i].name}: ${text == c ? 'SAME' : 'DIFFERENT'} | card="$text" | cpu="$c" | truth="${samples[i].truth}"');
      }
      say('$key: $ms ms for ${samples.length} readings (card), cpu ${cpuMs[key]?.round()} ms a line; lastOnAccelerator=${vision.lastOnAccelerator}; open=${vision.open}');
    }
    say('identical text on card and processor: $same of $total; CER on natural lines: card ${(100 * cardErr / len).toStringAsFixed(1)} %, processor ${(100 * cpuErr / len).toStringAsFixed(1)} % ($len chars)');
  }, skip: skipAll != null, timeout: long);

  testWidgets('3 sizes that are not ready go to the processor and make nothing', (tester) async {
    say('=== 3 not ready');
    final lines = await loadLines();
    final vision = await theVision();
    final before = await snapshot(plansRoot);
    final cases = <String, GlmPicture>{
      'rows 8, line (8x?)': await renderInkForGlmOcr(lines[3].strokes, rows: 8, pad: true),
      'rows 8, line 2': await renderInkForGlmOcr(lines[10].strokes, rows: 8, pad: true),
      'rows 10, unpadded width': await renderInkForGlmOcr(lines[5].strokes, rows: 10),
      'rows 10, 96 columns (10x192, not in the list)': await renderInkForGlmOcr(joined(lines.take(12).toList()), rows: 10, padTo: [96]),
      'rows 10, 128 columns (10x256, not in the list)': await renderInkForGlmOcr(joined(lines.take(16).toList()), rows: 10, padTo: [128]),
    };
    for (final e in cases.entries) {
      final p = e.value;
      final key = sizeKey(p);
      final ready = await AcceleratorPlans.isReady(visionPath, key);
      final w = Stopwatch()..start();
      for (var i = 0; i < 3; i++) {
        await featuresOf(vision, p);
      }
      say('${e.key} -> $key: readyOnDisk=$ready, 3 runs ${w.elapsedMilliseconds} ms, lastOnAccelerator=${vision.lastOnAccelerator}');
      expect(ready, isFalse);
      expect(vision.lastOnAccelerator, isFalse);
      // (and through the reader: the text comes from the processor)
      final r = await reader.readScored(visionPath, textPath, embPath, [p]);
      say('   reader text: "${vocabulary.decode(r.first.tokens)}" lastOnAccelerator=${vision.lastOnAccelerator}');
    }
    final after = await snapshot(plansRoot);
    say('plan cache diff (copy): ${diff(before, after)}');
    expect(diff(before, after), 'no change');
  }, skip: skipAll != null, timeout: long);

  testWidgets('4 a plan is made while the others read (the native lock)', (tester) async {
    say('=== 4 concurrency');
    final by = await samplesBySize();
    final lines = await loadLines();
    final vision = await theVision();
    final cardPic = by['10x16']!.first.picture, cpuPic = by['10x32']!.first.picture;
    final newPic = await renderInkForGlmOcr(lines[1].strokes, rows: 8, padTo: [4]); // (8x8)
    final newKey = sizeKey(newPic);
    expect(newKey, '8x8');
    expect(await AcceleratorPlans.isReady(visionPath, newKey), isFalse);
    expect(await vision.warm('10x16', inputsOf(cardPic), accept: acceptOf(cardPic)), isTrue);
    Future<List<int>> timeRuns(String what, int n, Future<void> Function() f) async {
      final t = <int>[];
      for (var i = 0; i < n; i++) {
        final w = Stopwatch()..start();
        await f();
        t.add(w.elapsedMilliseconds);
      }
      say('  $what: median ${median(t)} ms, max ${t.reduce(math.max)} ms over ${t.length}: $t');
      return t;
    }

    say('baseline (nothing compiling)');
    await timeRuns('card 10x16', 5, () async => await featuresOf(vision, cardPic));
    expect(vision.lastOnAccelerator, isTrue);
    await timeRuns('processor 10x32', 3, () async => await featuresOf(vision, cpuPic, cpu: true));
    final w = Stopwatch()..start();
    final snapBefore = await snapshot(plansRoot);
    var done = false;
    Object? failure;
    final compile = vision.prepare(newKey, inputsOf(newPic), accept: acceptOf(newPic)).then((_) => done = true, onError: (Object e) {
      failure = e;
      done = true;
    });
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(vision.compiling, newKey);
    say('compile of $newKey started; compiling=${vision.compiling}');
    final during = <String, List<int>>{'card': [], 'processor': [], 'card via reader (text)': [], 'new size via run (processor)': []};
    var round = 0;
    while (!done && w.elapsed < const Duration(minutes: 15)) {
      final a = Stopwatch()..start();
      await featuresOf(vision, cardPic);
      final onCard = vision.lastOnAccelerator;
      during['card']!.add(a.elapsedMilliseconds);
      if (onCard != true) say('  !! card reading round $round was not on the card');
      final b = Stopwatch()..start();
      await featuresOf(vision, cpuPic, cpu: true);
      during['processor']!.add(b.elapsedMilliseconds);
      final c = Stopwatch()..start();
      await featuresOf(vision, newPic);
      during['new size via run (processor)']!.add(c.elapsedMilliseconds);
      expect(vision.lastOnAccelerator, isFalse, reason: 'the size being made is read on the processor');
      if (round % 4 == 0) {
        final d = Stopwatch()..start();
        await reader.readScored(visionPath, textPath, embPath, [by['10x16']!.first.picture]);
        during['card via reader (text)']!.add(d.elapsedMilliseconds);
      }
      round++;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    for (final e in during.entries) {
      if (e.value.isNotEmpty) say('  DURING compile: ${e.key}: median ${median(e.value)} ms, max ${e.value.reduce(math.max)} ms over ${e.value.length}: ${e.value}');
    }
    await compile;
    say('compile of $newKey took ${w.elapsed.inSeconds} s; failure=$failure');
    expect(failure, isNull);
    final snapAfter = await snapshot(plansRoot);
    say('plan cache diff: ${diff(snapBefore, snapAfter)}');
    expect(await AcceleratorPlans.isReady(visionPath, newKey), isTrue);
    expect(vision.compiling, isNull);
    // a fresh session loads it without compiling
    await reader.close();
    _reader = null;
    final vision2 = await theVision();
    final snapMid = await snapshot(plansRoot);
    final ww = Stopwatch()..start();
    final ok = await vision2.warm(newKey, inputsOf(newPic), accept: acceptOf(newPic));
    say('fresh session: warm($newKey)=$ok in ${ww.elapsedMilliseconds} ms; plan files diff: ${diff(snapMid, await snapshot(plansRoot))}');
    expect(ok, isTrue);
    expect(diff(snapMid, await snapshot(plansRoot)), 'no change');
    final cpuF = await featuresOf(vision2, newPic, cpu: true), cardF = await featuresOf(vision2, newPic);
    say('new size $newKey: onCard=${vision2.lastOnAccelerator} relErr=${relError(cardF, cpuF).toStringAsFixed(4)}');
  }, skip: skipAll != null || skipCompile, timeout: const Timeout(Duration(minutes: 50)));

  testWidgets('5 TexTeller encoder on the card', (tester) async {
    say('=== 5 formula encoder');
    final enc = '$tellerDir/encoder-gpu.onnx';
    final before = await snapshot(plansRoot);
    expect(await AcceleratorPlans.isReady(enc, ''), isTrue);
    final options = OrtSessionOptions(intraOpNumThreads: 4, interOpNumThreads: 1, useArena: false, lowPriority: true);
    final session = await openWarmSession(enc, options: options);
    final files = formulaFiles();
    final pixels = [for (final f in files) await renderInkForTexTeller(readInk(f).strokes)];
    Future<Map<String, OrtValue>> inputs(Float32List p) async => {'pixel_values': await OrtValue.fromList(p, [1, 1, 448, 448])};
    bool right(Map<String, OrtValue> out) {
      final v = out['last_hidden_state'] ?? out.values.first;
      return v.shape.length == 3 && v.shape[1] == texTellerHidden[0] && v.shape[2] == texTellerHidden[1];
    }

    final w = Stopwatch()..start();
    final ok = await session.warm('', () => inputs(pixels[0]), accept: right);
    say('encoder warm=$ok load ${w.elapsedMilliseconds} ms open=${session.open}');
    expect(ok, isTrue);
    final times = <int>[];
    for (var i = 0; i < pixels.length; i++) {
      final t = Stopwatch()..start();
      final out = await session.run(() => inputs(pixels[i]), accept: right);
      final card = Float32List.fromList([for (final x in await (out['last_hidden_state'] ?? out.values.first).asFlattenedList()) (x as num).toDouble()]);
      times.add(t.elapsedMilliseconds);
      expect(session.lastOnAccelerator, isTrue);
      for (final o in out.values) {
        await o.dispose();
      }
      final cpuOut = await session.run(() => inputs(pixels[i]), accept: right, onProcessor: true);
      final cpu = Float32List.fromList([for (final x in await (cpuOut['last_hidden_state'] ?? cpuOut.values.first).asFlattenedList()) (x as num).toDouble()]);
      for (final o in cpuOut.values) {
        await o.dispose();
      }
      say('encoder ${files[i].split('/').last}: card run ${times.last} ms, relErr vs processor ${relError(card, cpu).toStringAsFixed(4)}');
    }
    await session.close();
    final after = await snapshot(plansRoot);
    say('plan cache diff after encoder: ${diff(before, after)}');
    expect(diff(before, after), 'no change');
    // the formulas end to end: the first reading loads the plan (the processor answers it), the later ones are on the card
    final teller = await OnnxTexTeller.open(enc, '$tellerDir/decoder.onnx', keepOpen: const Duration(minutes: 20));
    await teller.read(pixels[0]);
    await Future<void>.delayed(const Duration(seconds: 20));
    var same = 0;
    for (var i = 0; i < pixels.length; i++) {
      final t = Stopwatch()..start();
      final ids = await teller.read(pixels[i]);
      final eq = cpuFormula[files[i]] != null && ids.length == cpuFormula[files[i]]!.length && [for (var j = 0; j < ids.length; j++) ids[j] == cpuFormula[files[i]]![j]].every((x) => x);
      if (eq) same++;
      say('formula ${files[i].split('/').last}: ${eq ? 'SAME' : 'DIFFERENT'} tokens as the processor (${ids.length} vs ${cpuFormula[files[i]]?.length}), ${t.elapsedMilliseconds} ms');
    }
    say('formulas identical to the processor: $same of ${pixels.length}');
    await teller.close();
    say('plan cache diff after formulas: ${diff(before, await snapshot(plansRoot))}');
  }, skip: skipAll != null, timeout: long);

  testWidgets('6 LRU: sizes in rotation keep at most 2 accelerated sessions', (tester) async {
    say('=== 6 LRU');
    final by = await samplesBySize();
    final vision = await theVision();
    final keys = ['10x8', '10x12', '10x16', '10x24', '10x32', '10x48'];
    final before = await snapshot(plansRoot);
    var peak = 0, peakRss = 0;
    void note() {
      peak = math.max(peak, vision.open.length);
      peakRss = math.max(peakRss, ProcessInfo.currentRss);
    }

    say('A: warm() each size, 2 rounds in rotation (reload time per switch)');
    for (var round = 0; round < 2; round++) {
      for (final key in keys) {
        final pic = by[key]!.first.picture;
        final w = Stopwatch()..start();
        final ok = await vision.warm(key, inputsOf(pic), accept: acceptOf(pic));
        final warmMs = w.elapsedMilliseconds;
        final r = Stopwatch()..start();
        await featuresOf(vision, pic);
        say('  round $round $key: warm=$ok $warmMs ms, then a run ${r.elapsedMilliseconds} ms onCard=${vision.lastOnAccelerator}, open=${vision.open}, rss ${(ProcessInfo.currentRss / 1e9).toStringAsFixed(2)} GB');
        if (Platform.environment['TRIM'] == '1') say('  ${trimmed()}');
        note();
        expect(vision.open.length, lessThanOrEqualTo(2));
      }
    }
    await Future<void>.delayed(const Duration(seconds: 10));
    say('B: plain run() in rotation, 3 rounds (what a reader does: the processor answers while a size loads in the background)');
    var onCard = 0, calls = 0;
    final all = Stopwatch()..start();
    for (var round = 0; round < 3; round++) {
      for (final key in keys) {
        final pic = by[key]!.first.picture;
        final w = Stopwatch()..start();
        await featuresOf(vision, pic);
        calls++;
        if (vision.lastOnAccelerator == true) onCard++;
        say('  round $round $key: ${w.elapsedMilliseconds} ms onCard=${vision.lastOnAccelerator} open=${vision.open}');
        note();
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    say('B: $onCard of $calls runs answered by the card in ${all.elapsed.inSeconds} s; peak open sessions $peak; peak rss ${(peakRss / 1e9).toStringAsFixed(2)} GB');
    expect(peak, lessThanOrEqualTo(2));
    say('plan cache diff: ${diff(before, await snapshot(plansRoot))}');
    await reader.close();
    _reader = null;
  }, skip: skipAll != null, timeout: long);

  tearDownAll(() async {
    await _report?.flush();
    await _report?.close();
  });
}
