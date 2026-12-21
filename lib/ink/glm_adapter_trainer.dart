import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ai/device_memory.dart' show totalRamMb;
import '../collab/device_budget.dart' show DeviceBudget;
import '../llm/download.dart' show downloadToFile;
import '../llm/onnx_qwen.dart' show onnxThreads;
import '../llm/onnx_session.dart';
import '../models/canvas_models.dart';
import 'glm_adapter.dart';
import 'glm_ocr.dart';
import 'glm_ocr_service.dart';
import 'glm_tokenizer.dart';

/// Training the person's adapter (see [GlmAdapter]) on the lines they corrected, on the device, in the background.
///
/// What a line teaches: the model is shown the picture of the line as it is when it reads (the prompt, with the picture's vectors in their
/// places) and then the text the person says is written there; the loss is how surprised the model is by each of those tokens (and by the
/// end, `<|user|>`, which GLM-OCR really ends with). The graph `train_step.onnx` gives that loss and its gradient with respect to the
/// 7.4 million numbers of the adapter; here the gradients of four lines are added up, one step of Adam moves the numbers, and the whole
/// goes round [GlmAdapterTrainer.passes] times over the lines. The finished adapter is `adapter.bin`, which the reader picks up.

/// Where the training graph is: next to the model's files, fetched only by a device that trains. It is not published yet: change the
/// names and the address here when it is (and add the files to [GlmOcrService.publishedChecksums] then, not before: a download that is
/// checked against a hash that does not exist would fail the models of everyone).
///
/// The graph (tool/handwriting_bench/glm_onnx/lora: export_train_step.py with CKPT=1, then ts_4bit.py) has its weights in a file of
/// their own beside it. Measured on 12 Colab CPU cores with the app's onnxruntime: 586 MB of weights in 4 bits (the reading model's
/// scheme; a second copy quantised the other way round for the backward), 1.3 GB at most while it runs with the arena off, 2 s a line
/// of 161 tokens; it learns as the 16-bit graph did (loss 0.70, 0.38, 0.17 over three passes of 68 lines, against 0.70, 0.38, 0.17).
/// Each layer is worked out again in the backward instead of kept: without that it took 5 to 17 GB.
const glmTrainFiles = ['train_step.onnx', 'train_step.onnx.data'];
String get glmTrainStepUrlBase => GlmOcrService.repo;

/// The least memory a device must have to train (megabytes). The 4-bit graph took 1.3 GB at most on Colab (1.6 with ORT's arena), besides
/// the reader's own 1 GB; the gate stays at 8 GB devices until a run on a real 6 GB device shows the margin. A device sold with 8 GB
/// reports 7.3 to 8.0 GB, one with 6 GB under 6.0, so 7 GB tells them apart.
const glmTrainMinRamMb = 7000;

/// Whether this device has the memory to train: at least [glmTrainMinRamMb], and a way to tell (a browser does not).
Future<bool> glmDeviceCanTrain({Future<int?> Function()? ramMb}) async {
  final ram = await (ramMb ?? totalRamMb)();
  return ram != null && ram >= glmTrainMinRamMb;
}

/// The standard answer to "may training run now": a phone or a tablet only while it is charging; a computer (the battery is not asked
/// there, or it is on mains) always. A caller that also wants the device idle gives its own.
Future<bool> glmMayTrainNow() async {
  try {
    final reading = await DeviceBudget.readPlatform();
    return reading.charging ?? true;
  } catch (_) {
    return true;
  }
}

/// One line the person corrected: the strokes as they wrote them, and the text they say is there. [key] stays the same for the same
/// correction as long as it stands (the features of its picture are kept under it); a correction that is changed gets another key, or
/// the old features would be used. A line that is [synthetic] (strokes the app made, not the person's hand: a generated sample, a pasted
/// symbol) is never trained on.
class GlmTrainingPair {
  final String key;
  final List<DrawingStroke> strokes;
  final String text;
  final bool synthetic;
  const GlmTrainingPair({required this.key, required this.strokes, required this.text, this.synthetic = false});

  bool get usable => !synthetic && text.trim().isNotEmpty && strokes.any((s) => s.points.length >= 2);
}

/// Where the corrected lines come from (the correction screens and their storage give it; the trainer only asks).
abstract class GlmTrainingPairs {
  /// All the corrected lines there are now. Called when a training starts and for the count in the settings.
  Future<List<GlmTrainingPair>> pairs();
}

/// No lines (until the correction screens have a storage to give them).
class NoGlmTrainingPairs implements GlmTrainingPairs {
  const NoGlmTrainingPairs();
  @override
  Future<List<GlmTrainingPair>> pairs() async => const [];
}

/// A pair made ready: the vectors of its picture (from the vision network, [gridHeight] x [gridWidth] patches, one row of [glmHidden]
/// numbers for every 2 x 2 of them) and the ids of its text (without the end).
class GlmTrainingExample {
  final String key;
  final Float32List features;
  final int gridHeight, gridWidth;
  final List<int> tokens;

  /// The question the reader asks for this person (training must use the same one).
  final GlmPromptKind promptKind;
  const GlmTrainingExample(this.key, this.features, this.gridHeight, this.gridWidth, this.tokens, [this.promptKind = GlmPromptKind.plain]);

  int get promptLength => glmPromptBefore.length + (gridHeight ~/ glmMerge) * (gridWidth ~/ glmMerge) + promptKind.after.length;
}

/// What goes into the training graph for one example (see [glmTrainInputs]).
class GlmTrainInputs {
  /// [length] x [glmHidden] numbers.
  final Float32List embeddings;
  final int length;

  /// Three rows of [length]: time, height, width.
  final List<int> positions;

  /// 1 for a real token, 0 for padding at the end.
  final List<int> mask;
  final List<int> labelPositions, labelIds;
  final Float32List labelWeights;
  const GlmTrainInputs(this.embeddings, this.length, this.positions, this.mask, this.labelPositions, this.labelIds, this.labelWeights);
}

/// The end the model writes after a reading, which a label has after the text (`<|user|>`; the end of text, 59246, is not what it writes).
const glmLabelEnd = 59253;

/// The inputs for [example]: the prompt as the reader builds it (the words' vectors from [row], the picture's from the example), then the
/// vectors of the text's tokens; positions as the reader gives them while it decodes (the prompt's, then one more for each token, the same
/// on all three rows); the label of the prompt's last place is the first token, of each token the next, of the last the end.
/// With [padTokens] / [padLabels] the lists are made that long (a graph that was built for one size): padding has the mask 0 and the
/// label weight 0.
Future<GlmTrainInputs> glmTrainInputs(GlmTrainingExample example, Future<Float32List> Function(int id) row, {int? padTokens, int? padLabels}) async {
  final prompt = glmPrompt(example.gridHeight, example.gridWidth, example.promptKind);
  final promptPositions = glmPromptPositions(example.gridHeight, example.gridWidth, example.promptKind);
  final n = math.min(example.tokens.length, glmMaxTargetTokens);
  final p = prompt.length;
  final total = p + n;
  final length = padTokens ?? total;
  if (length < total) throw StateError('The example has $total tokens, the graph takes $length.');
  final labels = padLabels ?? n + 1;
  if (labels < n + 1) throw StateError('The example has ${n + 1} labels, the graph takes $labels.');
  final embeddings = Float32List(length * glmHidden);
  for (var i = 0; i < p; i++) {
    final Float32List source;
    if (prompt[i] == glmImageToken) {
      final at = (i - glmPromptBefore.length) * glmHidden;
      source = Float32List.sublistView(example.features, at, at + glmHidden);
    } else {
      source = await row(prompt[i]);
    }
    embeddings.setRange(i * glmHidden, (i + 1) * glmHidden, source);
  }
  for (var i = 0; i < n; i++) {
    embeddings.setRange((p + i) * glmHidden, (p + i + 1) * glmHidden, await row(example.tokens[i]));
  }
  var next = promptPositions.reduce(math.max) + 1;
  final positions = List<int>.filled(3 * length, 0);
  for (var r = 0; r < 3; r++) {
    for (var i = 0; i < p; i++) {
      positions[r * length + i] = promptPositions[r * p + i];
    }
    for (var i = 0; i < n; i++) {
      positions[r * length + p + i] = next + i;
    }
    // (padding goes on counting: its place is never looked at, the mask hides it)
    for (var i = total; i < length; i++) {
      positions[r * length + i] = next + (i - p);
    }
  }
  final labelPositions = List<int>.filled(labels, 0), labelIds = List<int>.filled(labels, 0);
  final weights = Float32List(labels);
  for (var i = 0; i <= n; i++) {
    labelPositions[i] = p - 1 + i;
    labelIds[i] = i < n ? example.tokens[i] : glmLabelEnd;
    weights[i] = 1;
  }
  return GlmTrainInputs(embeddings, length, positions, [for (var i = 0; i < length; i++) i < total ? 1 : 0], labelPositions, labelIds, weights);
}

/// One step of the training graph: the loss of [example] with the adapter [lora] and its gradient (as many numbers as [lora]).
abstract class GlmTrainStep {
  Future<({double loss, Float32List grad})> run(GlmTrainingExample example, Float32List lora);
  Future<void> close();
}

/// [GlmTrainStep] in ONNX Runtime: `train_step.onnx` with the word table of the reader for the vectors of the words.
class OnnxGlmTrainStep implements GlmTrainStep {
  final OrtSession _session;
  final GlmEmbeddings _table;

  /// The sizes the graph was built for, when it is not open on them (null: any).
  final int? _fixedTokens, _fixedLabels;
  OnnxGlmTrainStep._(this._session, this._table, this._fixedTokens, this._fixedLabels);

  static Future<OnnxGlmTrainStep> open(String trainPath, String embeddingsPath) async {
    final session = await openOnnxSession(trainPath, options: OrtSessionOptions(intraOpNumThreads: onnxThreads, interOpNumThreads: 1, useArena: false), accelerate: false);
    int? fixed(List<Map<String, dynamic>> infos, String name, int axis) {
      for (final i in infos) {
        if (i['name'] != name) continue;
        final shape = i['shape'] as List;
        if (axis < shape.length && (shape[axis] as num) > 0) return (shape[axis] as num).toInt();
      }
      return null;
    }

    int? tokens, labels;
    try {
      final infos = await session.getInputInfo();
      tokens = fixed(infos, 'inputs_embeds', 1);
      labels = fixed(infos, 'label_pos', 0);
    } catch (_) {
      // (a platform that cannot tell the shapes: the graph is taken to have them free)
    }
    return OnnxGlmTrainStep._(session, await GlmEmbeddings.open(embeddingsPath), tokens, labels);
  }

  @override
  Future<({double loss, Float32List grad})> run(GlmTrainingExample example, Float32List lora) async {
    final inputs = await glmTrainInputs(example, _table.row, padTokens: _fixedTokens, padLabels: _fixedLabels);
    final held = <OrtValue>[];
    try {
      final values = await Future.wait([
        OrtValue.fromList(inputs.embeddings, [1, inputs.length, glmHidden]),
        int64Value(inputs.positions, [3, 1, inputs.length]),
        int64Value(inputs.mask, [1, inputs.length]),
        int64Value(inputs.labelPositions, [inputs.labelPositions.length]),
        int64Value(inputs.labelIds, [inputs.labelIds.length]),
        OrtValue.fromList(inputs.labelWeights, [inputs.labelWeights.length]),
        OrtValue.fromList(lora, [lora.length]),
      ]);
      held.addAll(values);
      final out = await _session.run({
        'inputs_embeds': values[0],
        'position_ids': values[1],
        'attention_mask': values[2],
        'label_pos': values[3],
        'label_ids': values[4],
        'label_weight': values[5],
        'lora': values[6],
      });
      held.addAll(out.values);
      final lossList = await out['loss']!.asFlattenedList();
      final gradList = await out['grad']!.asFlattenedList();
      final grad = gradList is Float32List ? gradList : Float32List.fromList([for (final g in gradList) (g as num).toDouble()]);
      return (loss: (lossList.first as num).toDouble(), grad: grad);
    } finally {
      for (final v in held) {
        await v.dispose();
      }
    }
  }

  @override
  Future<void> close() async {
    await _session.close();
    await _table.close();
  }
}

/// Adam as PyTorch has it (no weight decay): the first and second moments of the gradient with their bias correction, over a list of
/// numbers that it moves in place. Pure Dart over [Float32List]: 7.4 million numbers a step take some tenths of a second.
class GlmAdam {
  final double learningRate, beta1, beta2, epsilon;
  final Float32List m, v;

  /// How many steps were taken.
  int t;

  GlmAdam(int count, {this.learningRate = 1e-4, this.beta1 = 0.9, this.beta2 = 0.999, this.epsilon = 1e-8, this.t = 0, Float32List? m, Float32List? v})
      : m = m ?? Float32List(count),
        v = v ?? Float32List(count);

  /// Moves [params] one step along [grad].
  void step(Float32List params, Float32List grad) {
    t++;
    final bias1 = 1 - math.pow(beta1, t), bias2Root = math.sqrt(1 - math.pow(beta2, t));
    final size = learningRate / bias1;
    for (var i = 0; i < params.length; i++) {
      final g = grad[i];
      final mi = beta1 * m[i] + (1 - beta1) * g;
      final vi = beta2 * v[i] + (1 - beta2) * g * g;
      m[i] = mi;
      v[i] = vi;
      params[i] -= size * mi / (math.sqrt(vi) / bias2Root + epsilon);
    }
  }
}

/// A training stopped half way, as it was after its last step of Adam that was saved: everything to go on from there.
class GlmTrainCheckpoint {
  final Float32List lora, m, v;

  /// Adam's steps; the steps the adapter had before this training began.
  final int adamSteps, baseSteps;

  /// Where the run was: the pass and the places of that pass's order that are done.
  final int pass, position;

  /// Which lines and texts it was for (see [GlmAdapterTrainer.signatureOf]); another set of lines starts over.
  final int signature;
  const GlmTrainCheckpoint({required this.lora, required this.m, required this.v, required this.adamSteps, required this.baseSteps, required this.pass, required this.position, required this.signature});

  static const _magic = 'GLMCKPT1';
  static const _header = 8 + 7 * 4;

  Uint8List toBytes() {
    final n = lora.length;
    final out = Uint8List(_header + 3 * n * 4);
    out.setRange(0, 8, _magic.codeUnits);
    final d = ByteData.sublistView(out);
    for (final (i, x) in [n, adamSteps, baseSteps, pass, position, signature, 0].indexed) {
      d.setUint32(8 + 4 * i, x, Endian.little);
    }
    out.setRange(_header, _header + n * 4, Uint8List.sublistView(lora));
    out.setRange(_header + n * 4, _header + 2 * n * 4, Uint8List.sublistView(m));
    out.setRange(_header + 2 * n * 4, _header + 3 * n * 4, Uint8List.sublistView(v));
    return out;
  }

  /// Null when [bytes] are not a checkpoint (or cut short).
  static GlmTrainCheckpoint? fromBytes(Uint8List bytes) {
    if (bytes.length < _header || String.fromCharCodes(bytes, 0, 8) != _magic) return null;
    final d = ByteData.sublistView(bytes);
    final n = d.getUint32(8, Endian.little);
    if (bytes.length != _header + 3 * n * 4) return null;
    Float32List part(int i) {
      final out = Float32List(n);
      Uint8List.sublistView(out).setRange(0, n * 4, bytes, _header + i * n * 4);
      return out;
    }

    return GlmTrainCheckpoint(
      lora: part(0),
      m: part(1),
      v: part(2),
      adamSteps: d.getUint32(12, Endian.little),
      baseSteps: d.getUint32(16, Endian.little),
      pass: d.getUint32(20, Endian.little),
      position: d.getUint32(24, Endian.little),
      signature: d.getUint32(28, Endian.little),
    );
  }
}

enum GlmTrainState { idle, preparing, training, finished, stopped, paused, noLines, failed }

/// How a training is going: for the settings screen.
class GlmTrainProgress {
  final GlmTrainState state;

  /// Steps of Adam done and to do in all, the pass (from 1) and how many there are, the loss of the last step (null before the first).
  final int step, totalSteps, pass, passes;
  final double? loss;

  /// While preparing: lines made ready and lines there are.
  final int prepared, lines;
  final String? error;
  const GlmTrainProgress({this.state = GlmTrainState.idle, this.step = 0, this.totalSteps = 0, this.pass = 0, this.passes = 0, this.loss, this.prepared = 0, this.lines = 0, this.error});

  bool get running => state == GlmTrainState.preparing || state == GlmTrainState.training;
}

class GlmAdapterTrainer {
  /// How many lines make one step of Adam, how many passes over the lines, and how many steps between two checkpoints.
  /// 4 passes: on 68 lines of one hand, read held out in 3 folds (tool/handwriting_bench/glm_onnx/lora/bench_app_route.py, this
  /// trainer's settings and graph), 4 passes read best (7.2 % CER against 10.8 % without an adapter); after 8 the adapter has learnt its
  /// lines by heart and reads worse (8.5 %), even with each picture turned and shifted a little every pass (7.7 %).
  final int accumulate, passes, checkpointEvery;
  final int seed;
  final double learningRate;

  /// The lines, made ready (the picture seen, the text in tokens).
  final Future<List<GlmTrainingExample>> Function(void Function(int done, int total) progress) _prepare;
  final Future<GlmTrainStep> Function() _openStep;
  final Future<bool> Function() _mayRun;
  final Future<bool> Function() _deviceCanTrain;

  /// The adapter the run starts from (null: a new one) and where the finished one goes, and the checkpoint file.
  final Future<void> Function(Float32List values, int steps) _saveAdapter;
  final Future<File> Function() _checkpointFile;
  final Float32List Function() _initial;

  /// Told when the adapter file was written (the reader picks the new one up).
  final void Function()? onAdapterWritten;

  final ValueNotifier<GlmTrainProgress> progress = ValueNotifier(const GlmTrainProgress());
  bool _cancel = false;
  Future<GlmTrainState>? _running;

  GlmAdapterTrainer({
    required Future<List<GlmTrainingExample>> Function(void Function(int, int) progress) prepare,
    required Future<GlmTrainStep> Function() openStep,
    required Future<void> Function(Float32List values, int steps) saveAdapter,
    required Future<File> Function() checkpointFile,
    Float32List Function()? initial,
    Future<bool> Function()? mayRun,
    Future<bool> Function()? deviceCanTrain,
    this.onAdapterWritten,
    this.accumulate = 4,
    this.passes = 4,
    this.checkpointEvery = 8,
    this.seed = 1,
    this.learningRate = 1e-4,
  })  : _prepare = prepare,
        _openStep = openStep,
        _saveAdapter = saveAdapter,
        _checkpointFile = checkpointFile,
        _initial = initial ?? (() => GlmAdapter.initial(seed: seed).values),
        _mayRun = mayRun ?? glmMayTrainNow,
        _deviceCanTrain = deviceCanTrain ?? glmDeviceCanTrain;

  /// The trainer of this app: the lines come from [pairs], seen by [glm]'s vision network (the features of each kept in the cache folder
  /// under the key of the line and the model), the graph is fetched next to the model's files when it is not there. [mayRun] says whether
  /// now is a good time (default [glmMayTrainNow]).
  factory GlmAdapterTrainer.forService(GlmOcrService glm, GlmTrainingPairs pairs, {Future<bool> Function()? mayRun, Future<bool> Function()? deviceCanTrain, Future<GlmQuality> Function()? quality, int passes = 4}) {
    final preparer = GlmExamplePreparer(glm, pairs, quality: quality);
    return GlmAdapterTrainer(
      prepare: preparer.prepare,
      openStep: () async {
        final dir = await glm.directory();
        await dir.create(recursive: true);
        for (final name in glmTrainFiles) {
          final f = File(p.join(dir.path, name));
          if (await f.exists()) continue;
          await downloadToFile('$glmTrainStepUrlBase/$name', '${f.path}.part');
          await File('${f.path}.part').rename(f.path);
        }
        return OnnxGlmTrainStep.open((await glm.file(glmTrainFiles.first)).path, (await glm.file('embeddings.bin')).path);
      },
      saveAdapter: (values, steps) async => GlmAdapter(values, steps: steps).write(await glm.directory()),
      checkpointFile: () async => File(p.join((await glm.directory()).path, 'adapter.train')),
      onAdapterWritten: glm.adapterChanged,
      mayRun: mayRun,
      deviceCanTrain: deviceCanTrain,
      passes: passes,
    );
  }

  /// A number that tells which lines (and which texts) a run is for: a checkpoint of other lines is not continued.
  static int signatureOf(List<GlmTrainingExample> examples) {
    final parts = [for (final e in examples) '${e.key}\n${e.tokens.join(',')}']..sort();
    final digest = sha256.convert(parts.join('\u0000').codeUnits).bytes;
    return ByteData.sublistView(Uint8List.fromList(digest)).getUint32(0, Endian.little);
  }

  /// The order of the lines in [pass]: the same for the same seed, so that a run that is continued goes where the first would have gone.
  List<int> orderOf(int count, int pass) => List.generate(count, (i) => i)..shuffle(math.Random(seed * 7919 + pass));

  bool get running => _running != null;

  /// Whether this device has the memory for training (asked once by the settings, which hide the entry otherwise).
  Future<bool> canTrainHere() => _deviceCanTrain();

  /// Asks the run to stop after the line it is on (it keeps what it has as a checkpoint).
  void cancel() => _cancel = true;

  /// Trains until done, stopped ([cancel]) or [mayRun] says no; a stopped run is continued by the next call. Does nothing if one runs.
  Future<GlmTrainState> start() => _running ??= _run().whenComplete(() => _running = null);

  void _set(GlmTrainProgress p) => progress.value = p;

  Future<GlmTrainState> _run() async {
    _cancel = false;
    GlmTrainStep? step;
    try {
      if (!await _deviceCanTrain()) {
        _set(const GlmTrainProgress(state: GlmTrainState.failed, error: 'This device has too little memory to train.'));
        return GlmTrainState.failed;
      }
      _set(const GlmTrainProgress(state: GlmTrainState.preparing));
      final examples = await _prepare((done, total) => _set(GlmTrainProgress(state: GlmTrainState.preparing, prepared: done, lines: total)));
      if (examples.isEmpty) {
        _set(const GlmTrainProgress(state: GlmTrainState.noLines));
        return GlmTrainState.noLines;
      }
      final signature = signatureOf(examples);
      final file = await _checkpointFile();
      var checkpoint = await _readCheckpoint(file);
      if (checkpoint != null && checkpoint.signature != signature) checkpoint = null;
      // (every run starts afresh over all the corrected lines, never from the adapter there is: going on from it would show old lines
      // again each time, and more passes than [passes] made the adapter read worse; see [passes])
      final lora = checkpoint?.lora ?? Float32List.fromList(_initial());
      final baseSteps = checkpoint?.baseSteps ?? 0;
      final adam = GlmAdam(lora.length, learningRate: learningRate, t: checkpoint?.adamSteps ?? 0, m: checkpoint?.m, v: checkpoint?.v);
      var pass = checkpoint?.pass ?? 0, position = checkpoint?.position ?? 0;
      final perPass = (examples.length + accumulate - 1) ~/ accumulate;
      final total = perPass * passes;
      step = await _openStep();
      final accumulated = Float32List(lora.length);
      var lastLoss = progress.value.loss;
      var savedAt = adam.t;

      Future<void> saveCheckpoint() async {
        await _writeCheckpoint(file, GlmTrainCheckpoint(lora: lora, m: adam.m, v: adam.v, adamSteps: adam.t, baseSteps: baseSteps, pass: pass, position: position, signature: signature));
        savedAt = adam.t;
      }

      void report() => _set(GlmTrainProgress(state: GlmTrainState.training, step: adam.t, totalSteps: total, pass: math.min(pass + 1, passes), passes: passes, loss: lastLoss, lines: examples.length));
      report();
      while (pass < passes) {
        final order = orderOf(examples.length, pass);
        while (position < order.length) {
          var inGroup = 0;
          var groupLoss = 0.0;
          accumulated.fillRange(0, accumulated.length, 0);
          final groupEnd = math.min(position + accumulate, order.length);
          for (var i = position; i < groupEnd; i++) {
            if (_cancel || !await _mayRun()) {
              // (what is half a group is dropped; the state is that of the last full step)
              if (adam.t > savedAt) await saveCheckpoint();
              final state = _cancel ? GlmTrainState.stopped : GlmTrainState.paused;
              _set(GlmTrainProgress(state: state, step: adam.t, totalSteps: total, pass: math.min(pass + 1, passes), passes: passes, loss: lastLoss, lines: examples.length));
              return state;
            }
            final r = await step.run(examples[order[i]], lora);
            if (r.grad.length != lora.length) throw StateError('The training graph gave ${r.grad.length} gradient numbers, ${lora.length} were expected.');
            if (r.loss.isNaN || r.loss.isInfinite) throw StateError('The loss is ${r.loss}.');
            for (var k = 0; k < accumulated.length; k++) {
              accumulated[k] += r.grad[k];
            }
            groupLoss += r.loss;
            inGroup++;
            // (give the screen its turn between lines)
            await Future<void>.delayed(Duration.zero);
          }
          for (var k = 0; k < accumulated.length; k++) {
            accumulated[k] /= inGroup;
          }
          adam.step(lora, accumulated);
          position = groupEnd;
          lastLoss = groupLoss / inGroup;
          if (position >= order.length) {
            pass++;
            position = 0;
          }
          if (adam.t - savedAt >= checkpointEvery && pass < passes) await saveCheckpoint();
          report();
          if (position == 0) break; // (the pass is done: the next has its own order)
        }
      }
      await _saveAdapter(lora, baseSteps + adam.t);
      onAdapterWritten?.call();
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      _set(GlmTrainProgress(state: GlmTrainState.finished, step: adam.t, totalSteps: total, pass: passes, passes: passes, loss: lastLoss, lines: examples.length));
      return GlmTrainState.finished;
    } catch (e, s) {
      debugPrint('glm training failed: $e\n$s');
      _set(GlmTrainProgress(state: GlmTrainState.failed, error: '$e'));
      return GlmTrainState.failed;
    } finally {
      await step?.close();
    }
  }

  Future<GlmTrainCheckpoint?> _readCheckpoint(File file) async {
    try {
      return await file.exists() ? GlmTrainCheckpoint.fromBytes(await file.readAsBytes()) : null;
    } catch (_) {
      return null;
    }
  }

  /// In one move: a temporary file renamed over the old (a stop in the middle leaves the checkpoint before).
  Future<void> _writeCheckpoint(File file, GlmTrainCheckpoint c) async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.part');
    await temporary.writeAsBytes(c.toBytes(), flush: true);
    await temporary.rename(file.path);
  }
}

/// Makes the lines of a [GlmTrainingPairs] ready for training: the text in tokens ([GlmTokenizer]) and the picture's vectors from the
/// vision network, kept on disk (in the app's cache folder) under the key of the line, the model and the size the picture was drawn at,
/// since they are the slow part (about 1 s a line) and every pass and every later training needs them again.
class GlmExamplePreparer {
  final GlmOcrService glm;
  final GlmTrainingPairs pairs;
  final Future<GlmQuality> Function()? quality;
  final Future<Directory> Function() _cacheDirectory;
  GlmTokenizer? _tokenizer;

  GlmExamplePreparer(this.glm, this.pairs, {this.quality, Future<Directory> Function()? cacheDirectory})
      : _cacheDirectory = cacheDirectory ?? (() async => Directory(p.join((await getApplicationCacheDirectory()).path, 'glm_train_features')));

  /// The lines that count: not synthetic, with text and ink.
  Future<List<GlmTrainingPair>> usablePairs() async => [for (final x in await pairs.pairs()) if (x.usable) x];

  Future<List<GlmTrainingExample>> prepare(void Function(int done, int total) progress) async {
    final usable = await usablePairs();
    final tokenizer = _tokenizer ??= await GlmTokenizer.load();
    final tag = await glm.visionTag();
    final q = await quality?.call() ?? GlmQuality.standard;
    final kind = glm.promptKind;
    final dir = await _cacheDirectory();
    await dir.create(recursive: true);
    final out = <GlmTrainingExample>[];
    progress(0, usable.length);
    for (final pair in usable) {
      try {
        final tokens = tokenizer.encodeTarget(pair.text);
        if (tokens.isEmpty) continue;
        final name = sha256.convert('${pair.key}\u0000$tag\u0000${q.rows}'.codeUnits).toString().substring(0, 32);
        final file = File(p.join(dir.path, '$name.f32'));
        var cached = await _readFeatures(file);
        if (cached == null) {
          final picture = await glm.pictureOf(pair.strokes, quality: q);
          final features = (await glm.featuresOf([picture])).single;
          cached = (features: features, gridHeight: picture.gridHeight, gridWidth: picture.gridWidth);
          await _writeFeatures(file, cached);
        }
        out.add(GlmTrainingExample(pair.key, cached.features, cached.gridHeight, cached.gridWidth, tokens, kind));
      } catch (e) {
        debugPrint('glm training: line ${pair.key} left out ($e)');
      }
      progress(out.length, usable.length);
    }
    // (features of lines that are gone are not kept: the cache holds what this run uses)
    return out;
  }

  static Future<({Float32List features, int gridHeight, int gridWidth})?> _readFeatures(File file) async {
    try {
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      final d = ByteData.sublistView(bytes);
      final gh = d.getUint32(0, Endian.little), gw = d.getUint32(4, Endian.little);
      final n = (gh ~/ glmMerge) * (gw ~/ glmMerge) * glmHidden;
      if (bytes.length != 8 + n * 4) return null;
      final features = Float32List(n);
      Uint8List.sublistView(features).setRange(0, n * 4, bytes, 8);
      return (features: features, gridHeight: gh, gridWidth: gw);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeFeatures(File file, ({Float32List features, int gridHeight, int gridWidth}) f) async {
    final out = Uint8List(8 + f.features.length * 4);
    final d = ByteData.sublistView(out);
    d.setUint32(0, f.gridHeight, Endian.little);
    d.setUint32(4, f.gridWidth, Endian.little);
    out.setRange(8, out.length, Uint8List.sublistView(f.features));
    final temporary = File('${file.path}.part');
    await temporary.writeAsBytes(out, flush: true);
    await temporary.rename(file.path);
  }
}
