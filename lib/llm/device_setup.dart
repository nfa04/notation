import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' show OrtProvider;

import 'onnx_runtime_packs.dart';

/// What the settings' "This device" card says and offers: whether the models can run faster here, and the one next step to get there.
enum DeviceStep {
  /// The models use the device's accelerator with the files that suit it: nothing to do.
  ready,

  /// The accelerator is in use, but an installed model has the file for the processor: offer the faster one.
  useFasterFiles,

  /// AMD (MIGraphX) needs a plan for each picture size, made once (minutes each): offer to make them.
  prepare,

  /// The device has an accelerator, but "Processor only" is chosen.
  switchedOff,

  /// Linux: the machine has a graphics card the app can use with a runtime that is not here yet: offer to fetch it.
  getRuntime,

  /// A runtime for the graphics card is chosen and starts with the next start of the app.
  restart,

  /// The runtime for the graphics card is running, but its card was not found (driver, ROCm or CUDA missing): say what it reported.
  runtimeFailed,

  /// Nothing to use here but the processor: the sizes for the processor are picked.
  processorOnly,
}

/// What [adviseDevice] works from, gathered by [readDeviceFacts] (separate, so that the advice can be tested without a device).
class DeviceFacts {
  /// The accelerators the runtime has here (none for the processor).
  final List<OrtProvider> available;

  /// The accelerator that is used, as the runtime itself reported it (null: none, or acceleration switched off).
  final OrtProvider? inUse;
  final bool accelerationOn;

  /// Runtime packs that suit the hardware (ids of [onnxRuntimeDownloads]); only where packs exist (Linux).
  final List<String> suggestedPacks;

  /// A pack is running now / one is chosen for the next start that is not the one running.
  final bool packRunning;
  final bool restartPending;

  /// What the runtime said went wrong at its start ('' : nothing).
  final String runtimeError;

  /// Installed models whose size is not the one recommended for this device (names for the user, like 'Handwriting').
  final List<String> notRecommended;

  /// The recommended files still to download for [notRecommended], in MB.
  final int fasterFilesMb;

  /// AMD: plans of picture sizes that are not made yet.
  final bool plansMissing;

  const DeviceFacts({
    this.available = const [],
    this.inUse,
    this.accelerationOn = true,
    this.suggestedPacks = const [],
    this.packRunning = false,
    this.restartPending = false,
    this.runtimeError = '',
    this.notRecommended = const [],
    this.fasterFilesMb = 0,
    this.plansMissing = false,
  });
}

/// The one step the card shows for [f].
DeviceStep adviseDevice(DeviceFacts f) {
  if (f.runtimeError.isNotEmpty && f.inUse == null) return DeviceStep.runtimeFailed;
  if (f.restartPending) return DeviceStep.restart;
  if (f.inUse != null) {
    if (f.notRecommended.isNotEmpty) return DeviceStep.useFasterFiles;
    if (f.plansMissing) return DeviceStep.prepare;
    return DeviceStep.ready;
  }
  if (!f.accelerationOn && f.available.isNotEmpty) return DeviceStep.switchedOff;
  if (f.packRunning) return DeviceStep.runtimeFailed;
  if (f.suggestedPacks.isNotEmpty) return DeviceStep.getRuntime;
  return DeviceStep.processorOnly;
}

/// The pack to fetch for [DeviceStep.getRuntime]: the first that suits.
OnnxRuntimeDownload? suggestedDownload(DeviceFacts f) =>
    f.suggestedPacks.isEmpty ? null : allOnnxRuntimeDownloads.where((d) => d.id == f.suggestedPacks.first).firstOrNull;

/// An accelerator, as the user knows it (no runtime names).
String acceleratorName(OrtProvider p) => switch (p) {
      OrtProvider.CORE_ML => 'the Apple chip (Neural Engine and graphics)',
      OrtProvider.CUDA => 'the NVIDIA graphics card',
      OrtProvider.MIGRAPHX => 'the AMD graphics card',
      OrtProvider.OPEN_VINO => 'the Intel graphics chip',
      OrtProvider.DIRECT_ML => 'the graphics card (DirectML)',
      OrtProvider.WEB_GPU => 'the graphics card, through the browser',
      OrtProvider.QNN => 'the Snapdragon chip',
      OrtProvider.NNAPI => 'the phone\'s AI chip',
      _ => p.name,
    };

/// The graphics card a pack is for, as the user knows it.
String packCardName(String id) => switch (id) {
      'cuda12' || 'cuda13' => 'an NVIDIA graphics card',
      'migraphx' => 'an AMD graphics card',
      'openvino' => 'an Intel graphics chip',
      'directml' => 'a DirectX 12 graphics card',
      _ => 'a graphics card',
    };
