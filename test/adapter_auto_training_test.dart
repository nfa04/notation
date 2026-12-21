import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/battery_files_io.dart' show onMainsFromMac, onMainsFromWindows;
import 'package:notes/collab/device_budget.dart';
import 'package:notes/ink/adapter_auto_training.dart';
import 'package:notes/ink/glm_adapter_trainer.dart';

/// A training step that does nothing but count (and lets a test act after a line).
class _Step implements GlmTrainStep {
  int calls = 0;
  void Function(int call)? afterRun;

  @override
  Future<({double loss, Float32List grad})> run(GlmTrainingExample e, Float32List lora) async {
    calls++;
    afterRun?.call(calls);
    return (loss: 1.0, grad: Float32List(lora.length));
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory dir;
  late Map<String, String> settings;
  late int lines;
  late BudgetReading reading;
  late Duration idle;
  late GlmAdapterTrainer trainer;
  late _Step step;
  late AdapterAutoTraining auto;

  AdapterAutoTraining make({bool canTrain = true}) {
    step = _Step();
    trainer = GlmAdapterTrainer(
      prepare: (progress) async => [for (var i = 0; i < 5; i++) GlmTrainingExample('k$i', Float32List(0), 2, 2, [1, 5])],
      openStep: () async => step,
      saveAdapter: (v, s) async {},
      checkpointFile: () async => File('${dir.path}/adapter.train'),
      initial: () => Float32List(4),
      mayRun: () => auto.mayRun(),
      deviceCanTrain: () async => canTrain,
      accumulate: 2,
      passes: 4,
      checkpointEvery: 2,
    );
    return auto = AdapterAutoTraining(
      trainer: () => trainer,
      lines: () async => lines,
      readSetting: (k) async => settings[k],
      writeSetting: (k, v) async => settings[k] = v,
      battery: () async => reading,
      idleFor: () => idle,
    );
  }

  /// Until the run has ended and the auto trainer has noted how it ended.
  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    while (trainer.running) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('auto_train_test');
    settings = {};
    lines = 40;
    reading = const BudgetReading(charging: true);
    idle = const Duration(minutes: 5);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('starts when there are enough new lines, it charges and the app is quiet', () async {
    make();
    expect(await auto.check(), isTrue);
    await settle();
    expect(step.calls, 5 * 4);
    expect(trainer.progress.value.state, GlmTrainState.finished);
  });

  test('fewer new lines than the limit start nothing; the limit can be changed', () async {
    make();
    lines = 29;
    expect(await auto.check(), isFalse);
    settings[AdapterAutoTraining.newLinesKey] = '10';
    expect(await auto.check(), isTrue);
    await settle();
  });

  test('a finished run is written down: nothing starts again until 30 new lines exist', () async {
    make();
    expect(await auto.check(), isTrue);
    await settle();
    expect(settings[AdapterAutoTraining.trainedLinesKey], '40');
    expect(settings.containsKey(AdapterAutoTraining.trainedAtKey), isTrue);
    expect(auto.trainedLines, 40);
    expect(auto.trainedAt, isNotNull);
    expect(await auto.check(), isFalse);
    lines = 69;
    expect(await auto.check(), isFalse, reason: '29 new');
    lines = 70;
    expect(await auto.check(), isTrue, reason: '30 new');
    await settle();
    expect(settings[AdapterAutoTraining.trainedLinesKey], '70');
  });

  test('not on a device without the memory; a chosen off stays off, a chosen on starts', () async {
    make(canTrain: false);
    expect(await auto.enabled(), isFalse);
    expect(await auto.check(), isFalse);
    make();
    expect(await auto.enabled(), isTrue);
    await auto.setEnabled(false);
    expect(await auto.check(), isFalse);
    await auto.setEnabled(true);
    expect(await auto.check(), isTrue);
    await settle();
  });

  test('charging policy: only a clear yes counts; a desktop platform that cannot tell never trains by itself', () async {
    make();
    reading = const BudgetReading(charging: false);
    expect(await auto.check(), isFalse, reason: 'on battery');
    reading = const BudgetReading();
    expect(await auto.check(), isFalse, reason: 'no signal is not mains');
    expect(await auto.mayRun(), isFalse);
    expect(await auto.charging(), isFalse);
    auto = make();
    final failing = AdapterAutoTraining(trainer: () => trainer, lines: () async => lines, readSetting: (k) async => settings[k], writeSetting: (k, v) async {}, battery: () async => throw StateError('no'), idleFor: () => idle);
    expect(await failing.check(), isFalse, reason: 'a reading that fails is not mains either');
    reading = const BudgetReading(charging: true);
    expect(await auto.check(), isTrue);
    await settle();
  });

  test('the system answers are read as the platforms give them', () {
    expect(onMainsFromWindows(1, 255), isTrue);
    expect(onMainsFromWindows(0, 1), isFalse);
    expect(onMainsFromWindows(255, 128), isTrue, reason: 'no battery: a desktop');
    expect(onMainsFromWindows(255, 255), isNull);
    expect(onMainsFromWindows(0, 128), isTrue);
    expect(onMainsFromMac('AC Power'), isTrue);
    expect(onMainsFromMac('Battery Power'), isFalse);
    expect(onMainsFromMac('something else'), isNull);
  });

  test('waits for quiet to start', () async {
    make();
    idle = const Duration(seconds: 30);
    expect(await auto.check(), isFalse);
    idle = const Duration(minutes: 3);
    expect(await auto.check(), isTrue);
    await settle();
  });

  test('a manual run is only asked about power, not about quiet', () async {
    make();
    idle = Duration.zero;
    expect(await auto.mayRun(), isTrue);
    reading = const BudgetReading(charging: false);
    expect(await auto.mayRun(), isFalse);
  });

  test('use pauses a run; at the next quiet moment it goes on from its checkpoint and is recorded when it finishes', () async {
    make();
    step.afterRun = (call) {
      if (call == 3) idle = const Duration(seconds: 1); // (the person touches the screen)
    };
    expect(await auto.check(), isTrue);
    await settle();
    expect(trainer.progress.value.state, GlmTrainState.paused);
    expect(settings.containsKey(AdapterAutoTraining.trainedLinesKey), isFalse, reason: 'not finished: not recorded');
    expect(File('${dir.path}/adapter.train').existsSync(), isTrue, reason: 'the checkpoint is kept');
    final before = step.calls;
    expect(await auto.check(), isFalse, reason: 'still in use');
    idle = const Duration(minutes: 3);
    lines = 41; // (a correction came meanwhile; the checkpoint is for the lines trained on, here the same five examples)
    expect(await auto.check(), isTrue, reason: 'a paused run is due again whatever the count');
    await settle();
    expect(trainer.progress.value.state, GlmTrainState.finished);
    expect(step.calls - before, lessThan(5 * 4), reason: 'it went on, it did not start over');
    expect(settings[AdapterAutoTraining.trainedLinesKey], '41');
  });

  test('unplugging pauses a run too', () async {
    make();
    step.afterRun = (call) {
      if (call == 3) reading = const BudgetReading(charging: false);
    };
    expect(await auto.check(), isTrue);
    await settle();
    expect(trainer.progress.value.state, GlmTrainState.paused);
    expect(await auto.check(), isFalse, reason: 'not charging');
    reading = const BudgetReading(charging: true);
    expect(await auto.check(), isTrue);
    await settle();
    expect(trainer.progress.value.state, GlmTrainState.finished);
  });

  test('a run the person stopped is not started again on the same lines', () async {
    make();
    step.afterRun = (call) {
      if (call == 3) trainer.cancel();
    };
    expect(await auto.check(), isTrue);
    await settle();
    expect(trainer.progress.value.state, GlmTrainState.stopped);
    expect(await auto.check(), isFalse);
    lines = 41;
    expect(await auto.check(), isTrue, reason: 'other lines: it may start');
    await settle();
  });
}
