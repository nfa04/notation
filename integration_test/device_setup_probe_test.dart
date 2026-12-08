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
import 'package:notes/ink/glm_vision_bench.dart' show glmSizesMissing, glmSizesToPrepare, precompileGlmSizes;
import 'package:notes/ink/handwriting_service.dart';
import 'package:notes/ink/math_service.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/llm/device_setup.dart';
import 'package:notes/llm/onnx_runtime_packs.dart';
import 'package:notes/screens/device_setup_card.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show inMemoryDatabasePath;

const probe = String.fromEnvironment('DEVICE_PROBE') == '1';
const weights = String.fromEnvironment('WEIGHTS');
// With PRECOMPILE=1 the card's "Prepare the graphics card" is pressed and waited for: plans are written to XDG_CACHE_HOME's plan folder
// (with the real one, the app's own plans are made: what the settings' button does).
const precompile = String.fromEnvironment('PRECOMPILE') == '1';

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
    if (handwriting != null) {
      debugPrint('handwriting sizes missing a plan: ${await glmSizesMissing(handwriting.glm, rows: handwriting.quality.rows)} of ${glmSizesToPrepare(rows: handwriting.quality.rows)}');
    }
    if (math != null) debugPrint('formula plan made: ${await math.encoderPlanned()}');
    final f = await readDeviceFacts(settings: settings, handwriting: handwriting, math: math);
    final step = adviseDevice(f);
    debugPrint('available: ${f.available.map((p) => p.name).toList()}, in use: ${f.inUse?.name}, acceleration on: ${f.accelerationOn}');
    debugPrint('suggested packs: ${f.suggestedPacks} (supported here: $onnxRuntimePacksSupported), pack running: ${f.packRunning}, '
        'restart pending: ${f.restartPending}, runtime error: "${f.runtimeError}"');
    debugPrint('not recommended: ${f.notRecommended}, faster files: ${f.fasterFilesMb} MB, plans missing: ${f.plansMissing}');
    debugPrint('step: ${step.name}, download: ${suggestedDownload(f)?.id}');

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DeviceSetupCard(
      settings: settings,
      handwriting: handwriting,
      math: math,
      // (as the settings' "Precompile picture sizes")
      prepare: handwriting == null ? null : (progress, cancelled) async {
        final rows = handwriting!.quality.rows;
        final total = glmSizesToPrepare(rows: rows).length + 1;
        await precompileGlmSizes(handwriting.glm, rows: rows, progress: (d, t) {
          debugPrint('${DateTime.now()} handwriting plans: $d of $t');
          progress(d, total);
        }, cancelled: cancelled);
        final m = math!;
        if (m.weights == TellerWeights.gpu && await m.encoderPlanned() == false) await m.precompileEncoder();
        progress(total, total);
      },
    ))));
    for (var i = 0; i < 50 && find.byKey(const ValueKey('device-step-reading')).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(ValueKey('device-step-${step.name}')), findsOneWidget);
    final text = tester.widget<app.Text>(find.byKey(ValueKey('device-step-${step.name}'))).data;
    debugPrint('card says: $text');

    if (precompile && step == DeviceStep.prepare) {
      await tester.tap(find.byKey(const ValueKey('device-prepare')));
      await tester.pump();
      final started = DateTime.now();
      while (find.byKey(const ValueKey('device-stop')).evaluate().isNotEmpty) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 5)));
        await tester.pump();
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
      await tester.pump();
      final error = find.byKey(const ValueKey('device-error'));
      debugPrint('prepare took ${DateTime.now().difference(started).inMinutes} min, error: ${error.evaluate().isEmpty ? 'none' : tester.widget<app.Text>(error).data}');
      debugPrint('handwriting sizes missing a plan now: ${await glmSizesMissing(handwriting!.glm, rows: handwriting.quality.rows)}, formula plan made: ${await math!.encoderPlanned()}');
      final now = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('device-step-'));
      debugPrint('card says now: ${(now.evaluate().first.widget.key as ValueKey<String>).value}');
    }
  }, skip: !probe, timeout: const Timeout(Duration(hours: 3)));
}
