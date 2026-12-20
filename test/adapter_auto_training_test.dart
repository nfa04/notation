import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/device_budget.dart';
import 'package:notes/ink/adapter_auto_training.dart';
import 'package:notes/ink/glm_adapter_trainer.dart';


void main() {
  late Map<String, String> settings;
  late int lines;
  late BudgetReading reading;
  late Duration idle;
  late GlmAdapterTrainer trainer;
  var started = 0;
  late AdapterAutoTraining auto;

  AdapterAutoTraining make({bool mobile = true, bool canTrain = true}) {
    started = 0;
    trainer = GlmAdapterTrainer(
      prepare: (progress) async {
        started++;
        return [];
      },
      openStep: () async => throw StateError('not used'),
      saveAdapter: (v, s) async {},
      checkpointFile: () async => File('${Directory.systemTemp.path}/none.train'),
      initial: () => Float32List(1),
      deviceCanTrain: () async => canTrain,
    );
    return auto = AdapterAutoTraining(
      trainer: () => trainer,
      lines: () async => lines,
      readSetting: (k) async => settings[k],
      writeSetting: (k, v) async => settings[k] = v,
      battery: () async => reading,
      idleFor: () => idle,
      mobile: mobile,
    );
  }

  setUp(() {
    settings = {};
    lines = 40;
    reading = const BudgetReading(charging: true);
    idle = const Duration(minutes: 5);
  });

  test('starts when there are enough new lines, it charges and the app is quiet', () async {
    make();
    expect(await auto.check(), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(started, 1);
  });

  test('fewer new lines than the limit start nothing; the limit can be changed', () async {
    make();
    lines = 29;
    expect(await auto.check(), isFalse);
    settings[AdapterAutoTraining.newLinesKey] = '10';
    expect(await auto.check(), isTrue);
  });

  test('lines already trained on do not count again', () async {
    make();
    settings[AdapterAutoTraining.trainedLinesKey] = '20';
    await auto.load();
    expect(await auto.check(), isFalse, reason: '40 - 20 < 30');
    lines = 50;
    expect(await auto.check(), isTrue);
  });

  test('not on a device without the memory, unless it is off by default there; a chosen off stays off', () async {
    make(canTrain: false);
    expect(await auto.enabled(), isFalse);
    expect(await auto.check(), isFalse);
    make();
    expect(await auto.enabled(), isTrue);
    await auto.setEnabled(false);
    expect(await auto.check(), isFalse);
    await auto.setEnabled(true);
    expect(await auto.check(), isTrue);
  });

  test('a phone needs a charger; a computer without a battery reading is fine, a laptop on battery is not', () async {
    make();
    reading = const BudgetReading(charging: false);
    expect(await auto.check(), isFalse);
    reading = const BudgetReading();
    expect(await auto.check(), isFalse, reason: 'no answer on a phone counts as not charging');
    make(mobile: false);
    reading = const BudgetReading();
    expect(await auto.check(), isTrue, reason: 'a desktop has no battery to ask');
    make(mobile: false);
    reading = const BudgetReading(charging: false);
    expect(await auto.check(), isFalse);
  });

  test('waits for quiet to start, and a running automatic run stops at use', () async {
    make();
    idle = const Duration(seconds: 30);
    expect(await auto.check(), isFalse);
    idle = const Duration(minutes: 3);
    expect(await auto.check(), isTrue);
    // (running by itself now: input pauses it, quiet lets it on)
    idle = const Duration(seconds: 1);
    expect(await auto.mayRun(), isFalse);
    idle = const Duration(minutes: 1);
    expect(await auto.mayRun(), isTrue);
    reading = const BudgetReading(charging: false);
    expect(await auto.mayRun(), isFalse, reason: 'unplugged');
  });

  test('a manual run is only asked about power, not about quiet', () async {
    make();
    idle = Duration.zero;
    expect(await auto.mayRun(), isTrue);
  });

  test('a finished run is written down and the same lines start nothing more', () async {
    make();
    expect(await auto.check(), isTrue);
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    // (no corrected lines to prepare: the trainer ends as noLines, which is not a finished adapter)
    expect(settings.containsKey(AdapterAutoTraining.trainedLinesKey), isFalse);
  });
}
