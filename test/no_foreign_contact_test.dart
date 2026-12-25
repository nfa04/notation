import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The privacy policy says that nothing is sent to Google for the web version's fonts and that ONNX Runtime's telemetry is off. Neither
/// shows in the app when it breaks (a plugin update, a new start script), so the sources are looked at here.
void main() {
  const plugin = 'packages/flutter_onnxruntime';
  const swift = 'flutter_onnxruntime/Sources/flutter_onnxruntime/FlutterOnnxruntimePlugin.swift';

  // the file, how it sets ORT_DISABLE_TELEMETRY, and how it makes the environment, which has to come after
  const environments = [
    ('$plugin/windows/src/session_manager.cc', 'SetEnvironmentVariableW(L"ORT_DISABLE_TELEMETRY", L"1")', 'return Ort::Env('),
    ('$plugin/linux/src/session_manager.cc', 'setenv("ORT_DISABLE_TELEMETRY", "1", 1)', 'return Ort::Env('),
    ('$plugin/ios/$swift', 'setenv("ORT_DISABLE_TELEMETRY", "1", 1)', 'try ORTEnv('),
    ('$plugin/macos/$swift', 'setenv("ORT_DISABLE_TELEMETRY", "1", 1)', 'try ORTEnv('),
    (
      '$plugin/android/src/main/kotlin/com/masicai/flutteronnxruntime/FlutterOnnxruntimePlugin.kt',
      'Os.setenv("ORT_DISABLE_TELEMETRY", "1", true)',
      'OrtEnvironment.getEnvironment()',
    ),
  ];
  for (final (file, off, environment) in environments) {
    test('the telemetry of ONNX Runtime is off before its environment is made: $file', () {
      final source = File(file).readAsStringSync();
      expect(environment.allMatches(source), hasLength(1), reason: 'every environment needs the switch before it');
      expect(source, contains(off));
      expect(source.indexOf(off), lessThan(source.indexOf(environment)));
    });
  }

  test('on Windows the events are turned off before the environment and before each session is made, run or closed', () {
    final source = File('$plugin/windows/src/session_manager.cc').readAsStringSync();
    expect(source, contains('DisableTelemetryEvents(nullptr)'));
    for (final use in ['return Ort::Env(', 'std::make_unique<Ort::Session>(', 'session->Run(', 'sessions_.clear()', 'sessions_.erase(']) {
      expect(use.allMatches(source), isNotEmpty, reason: use);
      for (final m in use.allMatches(source)) {
        final before = source.substring(0, m.start).split('\n');
        expect(before.skip(before.length - 6).join('\n'), contains('turnTelemetryOff();'), reason: use);
      }
    }
  });

  test('the web version fetches its fonts from its own folder', () {
    expect(File('web/flutter_bootstrap.js').readAsStringSync(),
        contains("fontFallbackBaseUrl: new URL('fallback_fonts/', document.baseURI).href"));
    // (whether they are the files this version of Flutter asks for is checked on the build: tool/fallback_fonts.py --check)
    final fonts = Directory('web/fallback_fonts').listSync(recursive: true).whereType<File>();
    expect(fonts.where((f) => f.path.contains('roboto')), isNotEmpty);
    expect(fonts.length, greaterThan(500));
  });
}
