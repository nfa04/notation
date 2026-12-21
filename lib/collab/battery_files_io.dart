import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart' show Utf8, Utf8Pointer, calloc;

/// The battery as Linux shows it in /sys/class/power_supply: the level in percent and whether it is charging, of the first battery
/// that has a level; null when there is none (a desktop, or not Linux).
Future<({int percent, bool charging})?> linuxBattery() async {
  if (!Platform.isLinux) return null;
  try {
    final dir = Directory('/sys/class/power_supply');
    if (!await dir.exists()) return null;
    for (final e in await dir.list().toList()) {
      final type = await _read('${e.path}/type');
      if (type != 'Battery') continue;
      final percent = int.tryParse(await _read('${e.path}/capacity') ?? '');
      if (percent == null) continue;
      final status = await _read('${e.path}/status');
      // (a full battery on the charger says "Full", one that stopped at a limit "Not charging": both are on power)
      return (percent: percent, charging: status != null && status != 'Discharging' && status != 'Unknown');
    }
  } on FileSystemException {
    // (a sandbox that does not show it)
  }
  return null;
}

Future<String?> _read(String path) async {
  try {
    return (await File(path).readAsString()).trim();
  } on FileSystemException {
    return null;
  }
}

/// Whether this computer runs on mains power, asked of the system itself: true on the charger (or with no battery at all, a desktop), false on
/// battery, null when it cannot tell (so it never counts as mains). Windows: `GetSystemPowerStatus`; macOS: IOKit's
/// `IOPSGetProvidingPowerSourceType` (a library call, which the app sandbox allows: no process is started); Linux: the battery files, and a
/// system that lists power supplies but has no battery is a desktop.
Future<bool?> desktopOnMains() async {
  try {
    if (Platform.isWindows) return _windowsOnMains();
    if (Platform.isMacOS) return _macOnMains();
    if (Platform.isLinux) {
      final b = await linuxBattery();
      if (b != null) return b.charging;
      return await Directory('/sys/class/power_supply').exists() ? true : null;
    }
  } catch (_) {
    // (a library that is not there, a call that fails: unknown)
  }
  return null;
}

bool? _windowsOnMains() {
  final kernel = ffi.DynamicLibrary.open('kernel32.dll');
  final get = kernel.lookupFunction<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>), int Function(ffi.Pointer<ffi.Uint8>)>('GetSystemPowerStatus');
  final status = calloc<ffi.Uint8>(12); // SYSTEM_POWER_STATUS: ACLineStatus, BatteryFlag, BatteryLifePercent, SystemStatusFlag, 2 x DWORD
  try {
    if (get(status) == 0) return null;
    return onMainsFromWindows(status[0], status[1]);
  } finally {
    calloc.free(status);
  }
}

/// ACLineStatus 1 is mains, 0 battery; a battery flag of 128 (and not 255, unknown) is no battery at all, which is mains; else unknown.
bool? onMainsFromWindows(int acLineStatus, int batteryFlag) {
  if (acLineStatus == 1) return true;
  if (batteryFlag == 128) return true;
  if (acLineStatus == 0) return false;
  return null;
}

bool? _macOnMains() {
  final io = ffi.DynamicLibrary.open('/System/Library/Frameworks/IOKit.framework/IOKit');
  final cf = ffi.DynamicLibrary.open('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation');
  final copyInfo = io.lookupFunction<ffi.Pointer<ffi.Void> Function(), ffi.Pointer<ffi.Void> Function()>('IOPSCopyPowerSourcesInfo');
  final providing = io.lookupFunction<ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>), ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>)>('IOPSGetProvidingPowerSourceType');
  final toC = cf.lookupFunction<ffi.Uint8 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, ffi.Int64, ffi.Uint32), int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, int, int)>('CFStringGetCString');
  final release = cf.lookupFunction<ffi.Void Function(ffi.Pointer<ffi.Void>), void Function(ffi.Pointer<ffi.Void>)>('CFRelease');
  final info = copyInfo();
  if (info == ffi.nullptr) return null;
  try {
    final type = providing(info); // (not owned: it goes with [info])
    if (type == ffi.nullptr) return null;
    final buffer = calloc<ffi.Uint8>(64);
    try {
      if (toC(type, buffer, 64, 0x08000100) == 0) return null; // kCFStringEncodingUTF8
      return onMainsFromMac(buffer.cast<Utf8>().toDartString());
    } finally {
      calloc.free(buffer);
    }
  } finally {
    release(info);
  }
}

/// "AC Power" is mains and so is a UPS; "Battery Power" is not; anything else is unknown.
bool? onMainsFromMac(String providing) => switch (providing) {
      'AC Power' || 'UPS Power' => true,
      'Battery Power' => false,
      _ => null,
    };
