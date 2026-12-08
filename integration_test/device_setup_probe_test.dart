// What the settings' "This device" card reads on a real machine (the native runtime over the method channel, the hardware in /sys) and the step
// it offers. Skipped unless DEVICE_PROBE=1, so CI never runs it. Run with a data folder of its own, so the library is not opened:
//   XDG_DATA_HOME=<empty folder> DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent \
//     flutter test integration_test/device_setup_probe_test.dart -d linux --dart-define=DEVICE_PROBE=1
// With WEIGHTS=standard or WEIGHTS=gpu it also reads the installed handwriting and formula models (put a hard-linked COPY of models/glm_ocr and
// models/texteller under <XDG_DATA_HOME>/io.github.nfa04.notation/models) with that size chosen, and the plans in XDG_CACHE_HOME.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/ink/handwriting_service.dart';
import 'package:notes/ink/math_service.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/llm/device_setup.dart';
import 'package:notes/llm/onnx_runtime_packs.dart';
import 'package:notes/screens/device_setup_card.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show inMemoryDatabasePath;

const probe = String.fromEnvironment('DEVICE_PROBE') == '1';
const weights = String.fromEnvironment('WEIGHTS');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the card reads this device and offers its step', (tester) async {
    AppDatabase.initFfi();
    final settings = SettingsRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    HandwritingService? handwriting;
    MathService? math;
    if (weights.isNotEmpty) {
      await settings.set(HandwritingService.weightsKey, weights);
      await settings.set(MathService.weightsKey, weights);
      await settings.set(MathService.settingKey, FormulaModel.texteller.name);
      handwriting = HandwritingService(readSetting: settings.get, writeSetting: settings.set);
      math = MathService(readSetting: settings.get, writeSetting: settings.set);
      await handwriting.load();
      await math.load();
      debugPrint('handwriting: installed ${handwriting.installed}, ${handwriting.weights.name} (recommended ${handwriting.recommendedWeights.name}); '
          'formulas: installed ${math.installed}, ${math.model.name} ${math.weights.name} (recommended ${math.recommendedWeights.name})');
    }
    final f = await readDeviceFacts(settings: settings, handwriting: handwriting, math: math);
    final step = adviseDevice(f);
    debugPrint('available: ${f.available.map((p) => p.name).toList()}, in use: ${f.inUse?.name}, acceleration on: ${f.accelerationOn}');
    debugPrint('suggested packs: ${f.suggestedPacks} (supported here: $onnxRuntimePacksSupported), pack running: ${f.packRunning}, '
        'restart pending: ${f.restartPending}, runtime error: "${f.runtimeError}"');
    debugPrint('not recommended: ${f.notRecommended}, faster files: ${f.fasterFilesMb} MB, plans missing: ${f.plansMissing}');
    debugPrint('step: ${step.name}, download: ${suggestedDownload(f)?.id}');

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DeviceSetupCard(settings: settings, handwriting: handwriting, math: math))));
    for (var i = 0; i < 50 && find.byKey(const ValueKey('device-step-reading')).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(ValueKey('device-step-${step.name}')), findsOneWidget);
    final text = tester.widget<app.Text>(find.byKey(ValueKey('device-step-${step.name}'))).data;
    debugPrint('card says: $text');
  }, skip: !probe);
}
