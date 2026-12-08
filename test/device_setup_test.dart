import 'package:flutter/material.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' show OrtProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/llm/device_setup.dart';
import 'package:notes/llm/onnx_runtime_packs.dart';
import 'package:notes/screens/device_setup_card.dart';
import 'package:notes/speech/speech_to_text.dart' show WhisperSpec;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('speech: the better model is recommended, the faster one where memory is short', () {
    expect(WhisperSpec.forDevice(16000), WhisperSpec.base);
    expect(WhisperSpec.forDevice(null), WhisperSpec.base);
    expect(WhisperSpec.forDevice(2000), WhisperSpec.tiny);
  });

  group('the advice', () {
    test('an accelerator in use with the right files: nothing to do', () {
      expect(adviseDevice(const DeviceFacts(available: [OrtProvider.CORE_ML], inUse: OrtProvider.CORE_ML)), DeviceStep.ready);
    });
    test('an accelerator in use, but a model has the file for the processor: offer the faster files', () {
      expect(adviseDevice(const DeviceFacts(inUse: OrtProvider.CORE_ML, notRecommended: ['Handwriting'])), DeviceStep.useFasterFiles);
    });
    test('AMD with plans missing: prepare, after the files are right', () {
      expect(adviseDevice(const DeviceFacts(inUse: OrtProvider.MIGRAPHX, plansMissing: true)), DeviceStep.prepare);
      expect(adviseDevice(const DeviceFacts(inUse: OrtProvider.MIGRAPHX, plansMissing: true, notRecommended: ['Formulas'])), DeviceStep.useFasterFiles);
    });
    test('an accelerator switched off in the settings', () {
      expect(adviseDevice(const DeviceFacts(available: [OrtProvider.CORE_ML], accelerationOn: false)), DeviceStep.switchedOff);
    });
    test('Linux with a card and no runtime for it: offer to fetch it, then ask for a restart', () {
      const f = DeviceFacts(suggestedPacks: ['migraphx']);
      expect(adviseDevice(f), DeviceStep.getRuntime);
      expect(suggestedDownload(f)?.id, 'migraphx');
      expect(adviseDevice(const DeviceFacts(suggestedPacks: ['migraphx'], restartPending: true)), DeviceStep.restart);
    });
    test('a runtime pack that runs but finds no card, or could not start', () {
      expect(adviseDevice(const DeviceFacts(suggestedPacks: ['migraphx'], packRunning: true)), DeviceStep.runtimeFailed);
      expect(adviseDevice(const DeviceFacts(suggestedPacks: ['migraphx'], runtimeError: 'libmigraphx missing')), DeviceStep.runtimeFailed);
    });
    test('nothing but the processor', () {
      expect(adviseDevice(const DeviceFacts()), DeviceStep.processorOnly);
    });
  });

  group('the card', () {
    late SettingsRepository settings;
    setUpAll(AppDatabase.initFfi);
    setUp(() async => settings = SettingsRepository(await AppDatabase.open(path: inMemoryDatabasePath)));

    testWidgets('fetches the runtime for the card, chooses it, and then asks for a restart', (tester) async {
      var facts = const DeviceFacts(suggestedPacks: ['migraphx']);
      OnnxRuntimePack? chosen;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DeviceSetupCard(
            settings: settings,
            facts: () async => facts,
            downloadPack: (d, progress) async {
              progress(1);
              return OnnxRuntimePack('migraphx-test', '/x/libonnxruntime.so');
            },
            choosePack: (p) async {
              chosen = p;
              facts = const DeviceFacts(suggestedPacks: ['migraphx'], restartPending: true);
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('device-step-getRuntime')), findsOneWidget);
      expect(find.textContaining('AMD'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('device-get-runtime')));
      await tester.pumpAndSettle();
      expect(chosen?.name, 'migraphx-test');
      expect(find.byKey(const ValueKey('device-step-restart')), findsOneWidget);
      expect(find.byKey(const ValueKey('device-get-runtime')), findsNothing);
    });

    testWidgets('says plainly when there is nothing to set up', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: DeviceSetupCard(settings: settings, facts: () async => const DeviceFacts()))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('device-step-processorOnly')), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('a failed step says why and leaves the button to try again', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DeviceSetupCard(
            settings: settings,
            facts: () async => const DeviceFacts(suggestedPacks: ['cuda13']),
            downloadPack: (d, progress) async => throw Exception('offline'),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('NVIDIA'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('device-get-runtime')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('device-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('device-get-runtime')), findsOneWidget);
    });
  });
}
