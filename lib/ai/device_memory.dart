import 'dart:io';
import 'dart:math' as math;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;

/// The device's memory in megabytes, or null when it cannot be told.
Future<int?> totalRamMb() async {
  if (kIsWeb) return null;
  try {
    if (Platform.isLinux) {
      // "MemTotal:       16324456 kB"
      final line = (await File('/proc/meminfo').readAsLines()).firstWhere((l) => l.startsWith('MemTotal:'));
      return int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!) ~/ 1024;
    }
    final info = DeviceInfoPlugin();
    if (Platform.isAndroid) return (await info.androidInfo).physicalRamSize;
    if (Platform.isIOS) return (await info.iosInfo).physicalRamSize;
    if (Platform.isMacOS) return (await info.macOsInfo).memorySize ~/ (1024 * 1024);
    if (Platform.isWindows) return (await info.windowsInfo).systemMemoryInMegabytes;
  } catch (_) {}
  return null;
}

/// The channel of MainActivity.kt that tells what the device and the app may use (the battery and the network are asked on it too).
const deviceChannel = MethodChannel('notation/device');

/// What an Android app may use of [totalMb], when its Java heap class is [largeClassMb] (`ActivityManager.getLargeMemoryClass()`).
/// A phone keeps a lot of RAM for the system, other apps and the graphics, and ends an app that takes too much: six tenths of the
/// memory is the most that counts. The heap class only limits the Java heap, and ONNX Runtime holds its weights in native memory, so
/// the class understates what a model may use: it is a floor, never the cap (four tenths of the memory at least). So:
/// min(total x 0.6, max(class, total x 0.4)).
int androidUsableMb(int totalMb, int largeClassMb) => math.min(totalMb * 0.6, math.max(largeClassMb.toDouble(), totalMb * 0.4)).round();

/// The memory an Android app can use, asked on [channel]; null when there is no answer (an older build, or a test without a channel).
Future<int?> androidUsableRamMb({MethodChannel channel = deviceChannel}) async {
  try {
    final answer = await channel.invokeMapMethod<String, dynamic>('memory');
    final total = (answer?['totalMb'] as num?)?.toInt();
    final large = (answer?['largeClassMb'] as num?)?.toInt();
    if (total == null || total <= 0) return null;
    return androidUsableMb(total, large ?? 0);
  } catch (_) {
    return null;
  }
}

/// The memory a model may count on. On iOS and iPadOS the system ends an app that uses too much, long before the memory of the device
/// is used up: about 12 GB of 16 GB on an iPad Pro, with the increased-memory-limit entitlement (ios/Runner/Runner.entitlements;
/// without it about 5 GB). Seven tenths of the memory of the device is a little under that. On Android see [androidUsableMb]. Elsewhere
/// the whole memory counts.
Future<int?> usableRamMb() async {
  final android = !kIsWeb && Platform.isAndroid;
  if (android) {
    final asked = await androidUsableRamMb();
    if (asked != null) return asked;
  }
  final total = await totalRamMb();
  if (total == null) return null;
  if (android) return androidUsableMb(total, 0); // (no answer from the app: the share of the physical memory)
  return !kIsWeb && Platform.isIOS ? (total * 0.7).round() : total;
}
