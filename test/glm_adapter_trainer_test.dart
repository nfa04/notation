import 'dart:io';
import 'dart:typed_data';

import 'dart:ui' show Color, Offset;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_adapter_trainer.dart';
import 'package:notes/ink/glm_ocr.dart';
import 'package:notation_content/models/canvas_models.dart';

const _n = 8;

/// loss = mean of (lora - target)^2 / 2, the target the first token of the example (a quadratic: Adam walks to it).
class _Quadratic implements GlmTrainStep {
  final List<String> seen = [];
  void Function()? afterRun;
  var calls = 0;

  @override
  Future<({double loss, Float32List grad})> run(GlmTrainingExample e, Float32List lora) async {
    calls++;
    seen.add(e.key);
    final target = e.tokens.first.toDouble();
    var loss = 0.0;
    final grad = Float32List(lora.length);
    for (var i = 0; i < lora.length; i++) {
      final d = lora[i] - target;
      loss += d * d / 2 / lora.length;
      grad[i] = d / lora.length;
    }
    afterRun?.call();
    return (loss: loss, grad: grad);
  }

  @override
  Future<void> close() async {}
}

List<GlmTrainingExample> _examples() => [for (var i = 0; i < 5; i++) GlmTrainingExample('k$i', Float32List(0), 2, 2, [i % 2 == 0 ? 1 : 3, 5])];

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('trainer_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  GlmAdapterTrainer make(_Quadratic step, {List<Float32List>? saved, bool Function()? may, int passes = 8}) => GlmAdapterTrainer(
        prepare: (progress) async => _examples(),
        openStep: () async => step,
        saveAdapter: (values, steps) async => saved?.add(Float32List.fromList([...values, steps.toDouble()])),
        checkpointFile: () async => File('${dir.path}/adapter.train'),
        initial: () => Float32List(_n),
        mayRun: () async => may?.call() ?? true,
        deviceCanTrain: () async => true,
        accumulate: 2,
        passes: passes,
        checkpointEvery: 2,
        learningRate: 0.05,
      );

  test('Adam: the same numbers as PyTorch after two steps', () {
    final params = Float32List.fromList([0.5, -1.0, 2.0]);
    final adam = GlmAdam(3, learningRate: 1e-3)
      ..step(params, Float32List.fromList([0.1, -0.2, 0.3]))
      ..step(params, Float32List.fromList([-0.05, 0.4, 0.0]));
    expect(adam.t, 2);
    expect(params[0], closeTo(0.49873366309403394, 1e-6));
    expect(params[1], closeTo(-0.9993661035654604, 1e-6));
    expect(params[2], closeTo(1.9983299418107914, 1e-6));
  });

  test('the loop lowers the loss, takes a step for every group of lines, and writes the adapter at the end', () async {
    final step = _Quadratic();
    final saved = <Float32List>[];
    final trainer = make(step, saved: saved);
    final first = <double>[];
    trainer.progress.addListener(() {
      final l = trainer.progress.value.loss;
      if (l != null && trainer.progress.value.step == 1) first.add(l);
    });
    expect(await trainer.start(), GlmTrainState.finished);
    expect(step.calls, 5 * 8, reason: 'every line in every pass');
    final done = trainer.progress.value;
    expect(done.step, 3 * 8, reason: '5 lines in groups of 2: 3 steps a pass');
    expect(done.totalSteps, 24);
    expect(done.loss!, lessThan(first.first / 3));
    expect(saved, hasLength(1));
    expect(saved.single.last, 24, reason: 'steps are written with the adapter');
    expect(File('${dir.path}/adapter.train').existsSync(), isFalse, reason: 'the checkpoint goes when the adapter is written');
  });

  test('the gradients of a group are averaged before the step', () async {
    // one pass, two lines in a group with targets 1 and 3: the mean gradient is that of the target 2
    final step = _Quadratic();
    final saved = <Float32List>[];
    final trainer = GlmAdapterTrainer(
      prepare: (_) async => [GlmTrainingExample('a', Float32List(0), 2, 2, [1]), GlmTrainingExample('b', Float32List(0), 2, 2, [3])],
      openStep: () async => step,
      saveAdapter: (v, s) async => saved.add(Float32List.fromList(v)),
      checkpointFile: () async => File('${dir.path}/c'),
      initial: () => Float32List(_n),
      deviceCanTrain: () async => true,
      mayRun: () async => true,
      accumulate: 4,
      passes: 1,
      learningRate: 0.1,
    );
    await trainer.start();
    // Adam's first step moves every number by lr (the sign of the gradient only): the mean gradient (0 - 2)/n is negative
    expect(saved.single.first, closeTo(0.1, 1e-4));
    expect(trainer.progress.value.step, 1);
  });

  test('a stopped run keeps a checkpoint and the next call goes on to the very same adapter', () async {
    final whole = <Float32List>[];
    await make(_Quadratic(), saved: whole).start();
    final dirCopy = dir;
    dir = Directory.systemTemp.createTempSync('trainer_test2');
    final interrupted = _Quadratic();
    final saved = <Float32List>[];
    final trainer = make(interrupted, saved: saved);
    interrupted.afterRun = () {
      if (interrupted.calls == 11) trainer.cancel(); // (in the middle of a group)
    };
    expect(await trainer.start(), GlmTrainState.stopped);
    expect(saved, isEmpty);
    expect(File('${dir.path}/adapter.train').existsSync(), isTrue);
    final stoppedAt = trainer.progress.value.step;
    expect(stoppedAt, 6, reason: 'two passes of three steps were whole, the group of the third was half');
    final resumed = _Quadratic();
    final t2 = make(resumed, saved: saved);
    expect(await t2.start(), GlmTrainState.finished);
    expect(t2.progress.value.step, 24);
    expect(resumed.calls, lessThan(40), reason: 'it did not start over');
    expect(saved.single, whole.single);
    dirCopy.deleteSync(recursive: true);
  });

  test('a checkpoint of other lines is not continued; a "no" from mayRun pauses', () async {
    final a = _Quadratic();
    final t1 = make(a);
    a.afterRun = () {
      if (a.calls == 4) t1.cancel();
    };
    await t1.start();
    expect(File('${dir.path}/adapter.train').existsSync(), isTrue);
    final fresh = GlmAdapterTrainer(
      prepare: (_) async => [GlmTrainingExample('other', Float32List(0), 2, 2, [2])],
      openStep: () async => _Quadratic(),
      saveAdapter: (v, s) async {},
      checkpointFile: () async => File('${dir.path}/adapter.train'),
      initial: () => Float32List(_n),
      deviceCanTrain: () async => true,
      mayRun: () async => true,
      passes: 2,
      accumulate: 1,
    );
    await fresh.start();
    expect(fresh.progress.value.step, 2, reason: 'started from nothing, not from step 2 of the old run');

    var allowed = 3;
    final paused = make(_Quadratic(), may: () => allowed-- > 0);
    expect(await paused.start(), GlmTrainState.paused);
  });

  test('no lines, and a device without the memory, do not train', () async {
    final none = GlmAdapterTrainer(prepare: (_) async => [], openStep: () async => _Quadratic(), saveAdapter: (v, s) async {}, checkpointFile: () async => File('${dir.path}/x'), deviceCanTrain: () async => true);
    expect(await none.start(), GlmTrainState.noLines);
    final weak = GlmAdapterTrainer(prepare: (_) async => _examples(), openStep: () async => _Quadratic(), saveAdapter: (v, s) async {}, checkpointFile: () async => File('${dir.path}/x'), deviceCanTrain: () async => false);
    expect(await weak.start(), GlmTrainState.failed);
    expect(await glmDeviceCanTrain(ramMb: () async => 8000), isTrue);
    expect(await glmDeviceCanTrain(ramMb: () async => 5800), isFalse);
    expect(await glmDeviceCanTrain(ramMb: () async => null), isFalse);
  });

  test('strokes that are synthetic, a text that is empty or ink that is none are no training lines', () {
    final ink = [DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(5, 5)])];
    expect(GlmTrainingPair(key: 'a', strokes: ink, text: 'Hallo').usable, isTrue);
    expect(GlmTrainingPair(key: 'a', strokes: ink, text: 'Hallo', synthetic: true).usable, isFalse);
    expect(GlmTrainingPair(key: 'a', strokes: ink, text: '  ').usable, isFalse);
    expect(const GlmTrainingPair(key: 'a', strokes: [], text: 'Hallo').usable, isFalse);
  });

  test('an example is trained with the question the reader asks for the person', () async {
    const gh = 2, gw = 4;
    Future<Float32List> row(int id) async => Float32List.fromList(List.filled(glmHidden, id.toDouble()));
    final features = Float32List(2 * glmHidden);
    final plain = GlmTrainingExample('k', features, gh, gw, [11]);
    final german = GlmTrainingExample('k', features, gh, gw, [11], GlmPromptKind.german);
    expect(german.promptLength, plain.promptLength + 5);
    final inputs = await glmTrainInputs(german, row);
    final after = GlmPromptKind.german.after;
    final first = 5 + 2;
    for (var i = 0; i < after.length; i++) {
      expect(inputs.embeddings[(first + i) * glmHidden], after[i].toDouble());
    }
    expect(inputs.embeddings[german.promptLength * glmHidden], 11.0);
  });

  test('the inputs of an example: prompt, then the text; labels shifted by one, ending with <|user|>', () async {
    const gh = 2, gw = 4; // 1 x 2 picture tokens
    final features = Float32List.fromList([for (var i = 0; i < 2 * glmHidden; i++) 1000.0 + i]);
    final example = GlmTrainingExample('k', features, gh, gw, [11, 12, 13]);
    Future<Float32List> row(int id) async => Float32List.fromList(List.filled(glmHidden, id.toDouble()));
    final inputs = await glmTrainInputs(example, row);
    final p = example.promptLength;
    expect(p, 5 + 2 + 7);
    expect(inputs.length, p + 3);
    expect(inputs.embeddings[0], glmPromptBefore.first.toDouble());
    expect(inputs.embeddings[5 * glmHidden], 1000.0, reason: 'the picture token takes the vision vector');
    expect(inputs.embeddings[6 * glmHidden + 1], 1000.0 + glmHidden + 1);
    expect(inputs.embeddings[p * glmHidden], 11.0);
    final prompt = glmPromptPositions(gh, gw);
    final next = prompt.reduce((a, b) => a > b ? a : b) + 1;
    final t = inputs.length;
    for (var r = 0; r < 3; r++) {
      expect(inputs.positions.sublist(r * t, r * t + p), prompt.sublist(r * p, (r + 1) * p));
      expect(inputs.positions.sublist(r * t + p, (r + 1) * t), [next, next + 1, next + 2]);
    }
    expect(inputs.labelPositions, [p - 1, p, p + 1, p + 2]);
    expect(inputs.labelIds, [11, 12, 13, 59253]);
    expect(inputs.labelWeights, [1, 1, 1, 1]);
    expect(inputs.mask, everyElement(1));
  });

  test('padding to the size a graph was built for', () async {
    final example = GlmTrainingExample('k', Float32List(2 * glmHidden), 2, 4, [11]);
    Future<Float32List> row(int id) async => Float32List(glmHidden);
    final inputs = await glmTrainInputs(example, row, padTokens: 30, padLabels: 6);
    expect(inputs.length, 30);
    expect(inputs.embeddings.length, 30 * glmHidden);
    expect(inputs.mask.sublist(14 + 1), everyElement(0));
    expect(inputs.mask.take(15), everyElement(1));
    expect(inputs.labelPositions, hasLength(6));
    expect(inputs.labelWeights, [1, 1, 0, 0, 0, 0]);
    expect(glmTrainInputs(example, row, padTokens: 10), throwsStateError);
  });

  test('a checkpoint survives its bytes, and cut ones are refused', () {
    final c = GlmTrainCheckpoint(lora: Float32List.fromList([1, 2, 3]), m: Float32List.fromList([4, 5, 6]), v: Float32List.fromList([7, 8, 9]), adamSteps: 5, baseSteps: 2, pass: 3, position: 4, signature: 99);
    final back = GlmTrainCheckpoint.fromBytes(c.toBytes())!;
    expect([back.lora, back.m, back.v], [c.lora, c.m, c.v]);
    expect([back.adamSteps, back.baseSteps, back.pass, back.position, back.signature], [5, 2, 3, 4, 99]);
    final bytes = c.toBytes();
    expect(GlmTrainCheckpoint.fromBytes(Uint8List.sublistView(bytes, 0, bytes.length - 1)), isNull);
  });
}
