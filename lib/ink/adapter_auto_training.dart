import 'dart:async';

import 'package:flutter/foundation.dart';

import '../collab/device_budget.dart';
import 'glm_adapter_trainer.dart';

/// When the person last did something in the app (a tap, a pen stroke, a key): the app stamps it from one listener at its root, and the
/// training of the personal adapter waits for quiet.
class AppActivity {
  static DateTime _last = DateTime.now();
  static void touch() => _last = DateTime.now();
  static Duration idleFor() => DateTime.now().difference(_last);
}

/// Trains the person's handwriting adapter by itself: once enough corrected lines have come since the last training, while the device is
/// charging and the app is idle. A run stops when the person uses the app or unplugs (the trainer keeps a checkpoint and the next
/// quiet moment goes on from it), and a run the person stopped by hand is not started again until there are more corrected lines.
///
/// - **Charging:** on a phone or a tablet only while charging (no answer counts as not charging). On a computer: when it is on mains or
///   has no battery (no answer counts as fine), so a laptop on battery does not train.
/// - **Idle:** starts after [startIdle] without input, and stops at the first input ([stopIdle] is how long ago the last may be).
/// - **Memory:** only where [GlmAdapterTrainer.canTrainHere]; the setting is on by default exactly there, and a person can turn it off.
class AdapterAutoTraining extends ChangeNotifier {
  static const enabledKey = 'adapter_auto_train';
  static const trainedLinesKey = 'adapter_trained_lines';
  static const trainedAtKey = 'adapter_trained_at';
  static const newLinesKey = 'adapter_auto_new_lines';

  /// New corrected lines (since the last finished training) that start a run.
  static const defaultNewLines = 30;

  /// How long the app must be quiet to start a run, and the quiet a running one stops at the loss of.
  static const startIdle = Duration(minutes: 2);
  static const stopIdle = Duration(seconds: 8);

  final GlmAdapterTrainer? Function() _trainer;
  final Future<int> Function() _lines;
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final Future<BudgetReading> Function() _battery;
  final Duration Function() _idleFor;
  final bool _mobile;
  final DateTime Function() _now;
  Timer? _timer;
  bool _autoRun = false;
  bool _checking = false;
  int _stoppedAtLines = -1;

  AdapterAutoTraining({
    required GlmAdapterTrainer? Function() trainer,
    required Future<int> Function() lines,
    required Future<String?> Function(String key) readSetting,
    required Future<void> Function(String key, String value) writeSetting,
    Future<BudgetReading> Function()? battery,
    Duration Function()? idleFor,
    bool? mobile,
    DateTime Function()? now,
  })  : _trainer = trainer,
        _lines = lines,
        _read = readSetting,
        _write = writeSetting,
        _battery = battery ?? DeviceBudget.readPlatform,
        _idleFor = idleFor ?? AppActivity.idleFor,
        _mobile = mobile ?? (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS),
        _now = now ?? DateTime.now;

  /// When the last training finished and with how many lines (null: never, or not known); for the note in the settings.
  DateTime? trainedAt;
  int trainedLines = 0;

  /// Whether the person turned it on or off; null: they did not, so it follows the device (on where it can train).
  Future<bool?> chosen() async {
    final v = await _read(enabledKey);
    return v == null ? null : v == '1';
  }

  Future<bool> enabled() async {
    final c = await chosen();
    if (c != null) return c;
    return await _trainer()?.canTrainHere() ?? false;
  }

  Future<void> setEnabled(bool on) async {
    await _write(enabledKey, on ? '1' : '0');
    notifyListeners();
  }

  Future<int> newLinesNeeded() async => (int.tryParse(await _read(newLinesKey) ?? '') ?? defaultNewLines).clamp(1, 100000);

  /// Reads what the last training left (for the settings).
  Future<void> load() async {
    trainedLines = int.tryParse(await _read(trainedLinesKey) ?? '') ?? 0;
    trainedAt = DateTime.tryParse(await _read(trainedAtKey) ?? '');
    notifyListeners();
  }

  /// Whether the device may train at this moment as far as power goes.
  Future<bool> charging() async {
    try {
      final c = (await _battery()).charging;
      return _mobile ? c ?? false : c ?? true;
    } catch (_) {
      return !_mobile;
    }
  }

  /// The question the trainer asks before every line: while an automatic run goes, the device must also still be quiet.
  Future<bool> mayRun() async {
    if (!await charging()) return false;
    if (_autoRun && _idleFor() < stopIdle) return false;
    return true;
  }

  /// Whether a run is due: on, enough new corrected lines (or a run that was cut off on the same lines), and not stopped by hand on these.
  Future<bool> due() async {
    final trainer = _trainer();
    if (trainer == null || !await enabled() || !await trainer.canTrainHere()) return false;
    final lines = await _lines();
    if (lines == _stoppedAtLines) return false;
    if (trainer.progress.value.state == GlmTrainState.paused) return true; // (cut off by use or unplugging: goes on from its checkpoint)
    return lines - trainedLines >= await newLinesNeeded();
  }

  /// Looks once and starts a run if one is due, the device charges and the app has been quiet. Returns whether one was started.
  Future<bool> check() async {
    final trainer = _trainer();
    if (trainer == null || trainer.running || _checking) return false;
    _checking = true;
    try {
      if (!await due() || !await charging() || _idleFor() < startIdle) return false;
      final lines = await _lines();
      _autoRun = true;
      unawaited(trainer.start().then((state) async {
        _autoRun = false;
        if (state == GlmTrainState.finished) {
          trainedLines = lines;
          trainedAt = _now();
          await _write(trainedLinesKey, '$lines');
          await _write(trainedAtKey, trainedAt!.toIso8601String());
          notifyListeners();
        } else if (state == GlmTrainState.stopped) {
          _stoppedAtLines = lines; // (the person stopped it: not again until there are other lines)
        }
      }));
      return true;
    } finally {
      _checking = false;
    }
  }

  /// Looks now and then (the first time soon).
  void start({Duration every = const Duration(minutes: 3)}) {
    if (_timer != null) return;
    _timer = Timer.periodic(every, (_) => unawaited(check()));
    unawaited(load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
