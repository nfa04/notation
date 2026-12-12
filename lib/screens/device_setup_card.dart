import '../util/user_message.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' show OrtProvider;
import 'package:material_symbols_icons/symbols.dart';

import '../data/settings_repository.dart';
import '../ink/glm_vision_bench.dart' show glmSizesMissing;
import '../ink/handwriting_service.dart';
import '../ink/math_service.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../llm/device_setup.dart';
import '../llm/onnx_acceleration_setting.dart';
import '../llm/onnx_runtime_packs.dart';
import '../llm/onnx_session.dart';

/// What [DeviceSetupCard] works from, read from the device and the models.
Future<DeviceFacts> readDeviceFacts({required SettingsRepository settings, HandwritingService? handwriting, MathService? math}) async {
  final available = await onnxAvailableAccelerators();
  final inUse = await onnxReportedAccelerator();
  final cpu = !onnxAccelerationEnabled; // (the setting as it was applied: no database read when the page opens)
  final info = await onnxRuntimeInfo();
  final suggested = onnxRuntimePacksSupported ? await suggestedRuntimeDownloads() : const <String>[];
  final notRecommended = <String>[];
  var mb = 0;
  if (handwriting != null && handwriting.installed && handwriting.reader == HandwritingReader.glm && handwriting.weights != handwriting.recommendedWeights) {
    notRecommended.add('Handwriting');
    if (!await handwriting.glm.hasFilesOf(handwriting.recommendedWeights)) mb += handwriting.recommendedWeights.megabytes;
  }
  if (math != null && math.installed && math.model == FormulaModel.texteller && math.weights != math.recommendedWeights) {
    notRecommended.add('Formulas');
    if (!await math.hasEncoderOf(math.recommendedWeights)) mb += math.recommendedWeights.megabytes;
  }
  var plansMissing = false;
  if (inUse == OrtProvider.MIGRAPHX) {
    if (handwriting != null && ((await glmSizesMissing(handwriting.glm, rows: handwriting.quality.rows))?.isNotEmpty ?? false)) plansMissing = true;
    if (math != null && await math.encoderPlanned() == false) plansMissing = true;
  }
  return DeviceFacts(
    available: available,
    inUse: inUse,
    accelerationOn: !cpu,
    suggestedPacks: suggested,
    packRunning: info != null && info.path.isNotEmpty,
    restartPending: info != null && info.error.isEmpty && info.chosen != info.path,
    runtimeError: info?.error ?? '',
    notRecommended: notRecommended,
    fasterFilesMb: mb,
    plansMissing: plansMissing,
  );
}

/// "This device", at the top of the AI settings: whether the models can run faster here, and one button for the next step to get there
/// (fetch the runtime for the graphics card, start again, take the faster files, prepare the card). Everything it does can also be done
/// one by one in the advanced settings.
class DeviceSetupCard extends StatefulWidget {
  final SettingsRepository settings;
  final HandwritingService? handwriting;
  final MathService? math;

  /// Makes the AMD card's plans (the same as "Precompile picture sizes"); null: nothing to make them for.
  final Future<void> Function(void Function(int done, int total) progress, bool Function() cancelled)? prepare;

  /// For tests: the facts instead of the device's, and what fetches a runtime pack.
  final Future<DeviceFacts> Function()? facts;
  final Future<OnnxRuntimePack> Function(OnnxRuntimeDownload d, void Function(double) progress)? downloadPack;
  final Future<void> Function(OnnxRuntimePack pack)? choosePack;

  const DeviceSetupCard({super.key, required this.settings, this.handwriting, this.math, this.prepare, this.facts, this.downloadPack, this.choosePack});

  @override
  State<DeviceSetupCard> createState() => _DeviceSetupCardState();
}

class _DeviceSetupCardState extends State<DeviceSetupCard> {
  DeviceFacts? _facts;
  bool _working = false;
  double? _progress;
  String? _error;
  bool _stop = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final f = await (widget.facts ?? () => readDeviceFacts(settings: widget.settings, handwriting: widget.handwriting, math: widget.math))();
      if (mounted) setState(() => _facts = f);
    } catch (e) {
      if (mounted) setState(() => _facts = const DeviceFacts());
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _working = true;
      _progress = null;
      _error = null;
      _stop = false;
    });
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => _error = userMessage(e));
    } finally {
      if (mounted) setState(() => _working = false);
      await _read();
    }
  }

  void _setProgress(double x) {
    if (mounted) setState(() => _progress = x);
  }

  Future<void> _getRuntime(OnnxRuntimeDownload d) => _run(() async {
        final pack = await (widget.downloadPack ?? (d, pr) async => downloadOnnxRuntimePack(d, folder: await onnxRuntimePackFolder(), progress: pr))(d, _setProgress);
        await (widget.choosePack ?? chooseOnnxRuntimePack)(pack);
      });

  Future<void> _useFasterFiles() => _run(() async {
        final h = widget.handwriting, m = widget.math;
        if (h != null && h.installed && h.weights != h.recommendedWeights) {
          await h.setWeights(h.recommendedWeights);
          await h.install();
        }
        if (m != null && m.installed && m.model == FormulaModel.texteller && m.weights != m.recommendedWeights) {
          await m.setWeights(m.recommendedWeights);
          await m.install();
        }
      });

  Future<void> _prepare() => _run(() => widget.prepare!((done, total) => _setProgress(total == 0 ? 0 : done / total), () => _stop));

  Future<void> _switchOn() => _run(() async {
        await widget.settings.set(onnxAccelerationSetting, 'auto');
        await applyOnnxAcceleration(widget.settings.get);
      });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = Theme.of(context).textTheme.bodySmall!.copyWith(color: scheme.onSurfaceVariant);
    final f = _facts;
    final step = f == null ? null : adviseDevice(f);
    final download = f == null ? null : suggestedDownload(f);
    final card = f?.inUse ?? f?.available.firstOrNull;

    final (String text, Widget? button) = switch (step) {
      null => (tr('Looking at what this device can do...'), null),
      DeviceStep.ready => (tr('The models run on {card}, with the files that suit it.', {'card': tr(acceleratorName(f!.inUse!))}), null),
      DeviceStep.useFasterFiles => (
          tr('The models run on {card}, but some still use the files made for the processor: {models}. The files made for the card read as well, and faster.', {'card': tr(acceleratorName(f!.inUse!)), 'models': f.notRecommended.map(tr).join(', ')}),
          FilledButton.icon(
            key: const ValueKey('device-faster-files'),
            onPressed: _useFasterFiles,
            icon: const Icon(Symbols.bolt, size: 18),
            label: Text(f.fasterFilesMb > 0 ? tr('Use the faster files ({mb} MB)', {'mb': '${f.fasterFilesMb}'}) : tr('Use the faster files')),
          ),
        ),
      DeviceStep.prepare => (
          tr('One more step: the graphics card works out how to read each size of a line of writing. It takes a while, once (you can go on writing meanwhile; until it is done, lines are read on the processor).'),
          widget.prepare == null ? null : FilledButton.icon(key: const ValueKey('device-prepare'), onPressed: _prepare, icon: const Icon(Symbols.bolt, size: 18), label: Text(tr('Prepare the graphics card'))),
        ),
      DeviceStep.switchedOff => (
          tr('This device has {card}, but the models are set to run on the processor only.', {'card': tr(acceleratorName(card!))}),
          OutlinedButton(key: const ValueKey('device-switch-on'), onPressed: _switchOn, child: Text(tr('Use it'))),
        ),
      DeviceStep.getRuntime => (
          tr('This computer has {card}. Handwriting and formulas are read several times faster on it, once its runtime is downloaded (it needs {needs}).', {'card': tr(packCardName(download!.id)), 'needs': tr(download.needs)}),
          FilledButton.icon(key: const ValueKey('device-get-runtime'), onPressed: () => _getRuntime(download), icon: const Icon(Symbols.bolt, size: 18), label: Text(tr('Set up for this device'))),
        ),
      DeviceStep.restart => (tr('The runtime for the graphics card is ready. Close the app and start it again to use it; this card then shows the next step.'), null),
      DeviceStep.runtimeFailed => (
          f!.runtimeError.isNotEmpty
              ? tr('The runtime for the graphics card could not be started: {why}. The models run on the processor.', {'why': f.runtimeError})
              : tr('The runtime for the graphics card is running, but it found no graphics card it can use (a driver may be missing). The models run on the processor.'),
          null,
        ),
      DeviceStep.processorOnly => (tr('The models run on the processor of this device. The sizes that suit it are picked for you.'), null),
    };

    return Card(
      key: const ValueKey('device-setup'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(step == DeviceStep.ready ? Symbols.bolt : Symbols.memory, size: 20, color: step == DeviceStep.ready ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text('This device', style: Theme.of(context).textTheme.titleMedium),
          ]),
          const SizedBox(height: 8),
          Text(text, key: ValueKey('device-step-${step?.name ?? 'reading'}'), style: muted),
          if (_working) ...[
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: LinearProgressIndicator(value: _progress)),
              if (step == DeviceStep.prepare) ...[
                const SizedBox(width: 8),
                TextButton(key: const ValueKey('device-stop'), onPressed: _stop ? null : () => setState(() => _stop = true), child: Text(tr('Stop'))),
              ],
            ]),
          ] else if (button != null) ...[
            const SizedBox(height: 12),
            button,
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(tr('That did not work: {why}', {'why': _error!}), key: const ValueKey('device-error'), style: muted.copyWith(color: scheme.error)),
          ],
        ]),
      ),
    );
  }
}

