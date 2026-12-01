import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:flutter_onnxruntime/src/flutter_onnxruntime_method_channel.dart';
import 'package:flutter_onnxruntime/src/flutter_onnxruntime_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// What the Dart side of the plugin does without any native code: the arguments it checks before a call is made, the maps it builds for
/// the platforms, what it makes of their answers and their errors. A fake native side answers on the method channel; what the native
/// ONNX Runtime does with the calls is not tested here (see the end of this file).
class _TempPaths extends PathProviderPlatform {
  final String dir;
  _TempPaths(this.dir);
  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_onnxruntime');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late Object? Function(MethodCall call) answer;
  late OnnxRuntime ort;

  setUp(() {
    FlutterOnnxruntimePlatform.instance = MethodChannelFlutterOnnxruntime();
    calls = [];
    answer = (call) => null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return answer(call);
    });
    ort = OnnxRuntime();
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Map<String, Object?> session([String id = 's1']) => {'sessionId': id, 'inputNames': ['x'], 'outputNames': ['y']};

  group('session options', () {
    test('nothing set is an empty map, so the platform keeps its defaults', () {
      expect(OrtSessionOptions().toMap(), isEmpty);
      expect(OrtRunOptions().toMap(), isEmpty);
    });

    test('everything set is passed on with the names the native code reads', () {
      final map = OrtSessionOptions(
        intraOpNumThreads: 4,
        interOpNumThreads: 2,
        providers: [OrtProvider.CUDA, OrtProvider.CPU],
        useArena: false,
        deviceId: 1,
        sessionConfigs: {'mlas.disable_kleidiai': '1'},
        lowPriority: true,
        ownThread: true,
        providerOptions: {OrtProvider.CORE_ML: {'ModelFormat': 'MLProgram'}},
        logSeverityLevel: 1,
        profile: true,
        freeDimensions: {'batch_size': 1},
      ).toMap();
      expect(map, {
        'profile': true,
        'freeDimensions': {'batch_size': 1},
        'intraOpNumThreads': 4,
        'interOpNumThreads': 2,
        'providers': ['CUDA', 'CPU'],
        'useArena': false,
        'deviceId': 1,
        'sessionConfigs': {'mlas.disable_kleidiai': '1'},
        'lowPriority': true,
        'ownThread': true,
        'providerOptions': {'CORE_ML': {'ModelFormat': 'MLProgram'}},
        'logSeverityLevel': 1,
      });
    });

    test('empty lists and maps, and flags that are false, are left out', () {
      final map = OrtSessionOptions(providers: [], sessionConfigs: {}, providerOptions: {}, freeDimensions: {}, lowPriority: false, ownThread: false, profile: false).toMap();
      expect(map, isEmpty);
    });

    test('a value of zero or false that was set on purpose is kept where it means something', () {
      expect(OrtSessionOptions(intraOpNumThreads: 0, deviceId: 0, useArena: false, logSeverityLevel: 0).toMap(), {'intraOpNumThreads': 0, 'deviceId': 0, 'useArena': false, 'logSeverityLevel': 0});
      expect(OrtRunOptions(logSeverityLevel: 0, logVerbosityLevel: 0, terminate: false).toMap(), {'logSeverityLevel': 0, 'logVerbosityLevel': 0, 'terminate': false});
    });

    test('a session is made with the model path and the options as the channel carries them', () async {
      answer = (call) => session();
      final s = await ort.createSession('/m/model.onnx', options: OrtSessionOptions(providers: [OrtProvider.XNNPACK]));
      expect(calls.single.method, 'createSession');
      expect(calls.single.arguments, {'modelPath': '/m/model.onnx', 'sessionOptions': {'providers': ['XNNPACK']}});
      expect(s.id, 's1');
      expect(s.inputNames, ['x']);
      expect(s.outputNames, ['y']);
    });

    test('with no options an empty map is sent, never null', () async {
      answer = (call) => session();
      await ort.createSession('/m/model.onnx');
      expect((calls.single.arguments as Map)['sessionOptions'], <String, Object?>{});
    });
  });

  group('what the platform answers', () {
    test('a session answer with no names has empty lists; one with no id is an error, not a half session', () async {
      answer = (call) => {'sessionId': 's'};
      final s = await ort.createSession('/m');
      expect(s.inputNames, isEmpty);
      expect(s.outputNames, isEmpty);
      answer = (call) => <Object?, Object?>{};
      await expectLater(ort.createSession('/m'), throwsA(isA<TypeError>()));
    });

    test('a null answer where a map was expected is an empty map', () async {
      answer = (call) => null;
      expect(await FlutterOnnxruntimePlatform.instance.getMetadata('s'), isEmpty);
      expect(await FlutterOnnxruntimePlatform.instance.getInputInfo('s'), isEmpty);
      expect(await FlutterOnnxruntimePlatform.instance.getOutputInfo('s'), isEmpty);
      expect(await FlutterOnnxruntimePlatform.instance.getAvailableProviders(), isEmpty);
    });

    test('keys that arrive as anything are made text', () async {
      answer = (call) => <Object?, Object?>{1: 'a', 'b': 2};
      expect(await FlutterOnnxruntimePlatform.instance.getMetadata('s'), {'1': 'a', 'b': 2});
    });

    test('metadata missing fields get empty defaults', () {
      final m = OrtModelMetadata.fromMap({'graphName': 'g'});
      expect(m.graphName, 'g');
      expect(m.producerName, '');
      expect(m.version, 0);
      expect(m.customMetadataMap, isEmpty);
      final back = OrtModelMetadata.fromMap(OrtModelMetadata.fromMap({'producerName': 'p', 'version': 3, 'customMetadataMap': {'k': 'v'}}).toMap());
      expect(back.producerName, 'p');
      expect(back.version, 3);
      expect(back.customMetadataMap, {'k': 'v'});
    });

    test('the session reads its metadata and the shapes of its inputs and outputs', () async {
      answer = (call) => switch (call.method) {
            'createSession' => session(),
            'getMetadata' => {'producerName': 'pt'},
            'getInputInfo' => [<Object?, Object?>{'name': 'x', 'shape': [1, 3]}],
            'getOutputInfo' => [<Object?, Object?>{'name': 'y', 'shape': [1]}],
            _ => null,
          };
      final s = await ort.createSession('/m');
      expect((await s.getMetadata()).producerName, 'pt');
      expect(await s.getInputInfo(), [{'name': 'x', 'shape': [1, 3]}]);
      expect((await s.getOutputInfo()).single['name'], 'y');
      expect(calls.where((c) => c.method == 'getInputInfo').single.arguments, {'sessionId': 's1'});
    });

    test('the runtime in use is read from the answer, missing fields show as null text and not as a crash', () async {
      answer = (call) => {'version': '1.22.0', 'path': '', 'error': '', 'chosen': '/packs/x'};
      final info = await ort.getRuntimeInfo();
      expect((info.version, info.path, info.error, info.chosen), ('1.22.0', '', '', '/packs/x'));
      answer = (call) => <Object?, Object?>{};
      expect((await ort.getRuntimeInfo()).version, 'null');
    });

    test('choosing a runtime sends the path and nothing else', () async {
      await ort.chooseRuntime('/packs/x/libonnxruntime.so');
      await ort.chooseRuntime('');
      expect(calls.map((c) => c.arguments), [{'path': '/packs/x/libonnxruntime.so'}, {'path': ''}]);
    });
  });

  group('providers', () {
    test('names the plugin knows become values, in the order given', () async {
      answer = (call) => ['CPU', 'XNNPACK', 'CUDA'];
      expect(await ort.getAvailableProviders(), [OrtProvider.CPU, OrtProvider.XNNPACK, OrtProvider.CUDA]);
    });

    test('a name from a newer runtime is left out instead of breaking the call', () async {
      answer = (call) => ['CPU', 'SOMETHING_NEW', 'WEBGPU', 'cpu', ''];
      expect(await ort.getAvailableProviders(), [OrtProvider.CPU]);
    });

    test('every provider has a name the native code can match (upper case with underscores)', () {
      for (final p in OrtProvider.values) {
        expect(p.name, matches(RegExp(r'^[A-Z][A-Z_]*$')), reason: p.name);
      }
      expect(OrtProvider.values.map((p) => p.name).toSet(), hasLength(OrtProvider.values.length));
    });
  });

  group('values', () {
    test('a tensor made of numbers takes the type by what is in it', () async {
      answer = (call) => {'valueId': 'v', 'dataType': 'float32', 'shape': [2]};
      await OrtValue.fromList([1.5, 2], [2]);
      expect(calls.last.arguments['sourceType'], 'float32');
      expect(calls.last.arguments['data'], isA<Float32List>());
      answer = (call) => {'valueId': 'v', 'dataType': 'int32', 'shape': [2]};
      await OrtValue.fromList([1, 2], [2]);
      expect(calls.last.arguments['sourceType'], 'int32');
      answer = (call) => {'valueId': 'v', 'dataType': 'int64', 'shape': [2]};
      await OrtValue.fromList([1, 3000000000], [2]);
      expect(calls.last.arguments['sourceType'], 'int64');
      await OrtValue.fromList([true, false], [2]);
      expect(calls.last.arguments['sourceType'], 'bool');
      await OrtValue.fromList(['a', 'b'], [2]);
      expect(calls.last.arguments['sourceType'], 'string');
      await OrtValue.fromList(Uint8List.fromList([1, 2]), [2]);
      expect(calls.last.arguments['sourceType'], 'uint8');
    });

    test('nested lists are flattened, and the count has to match the shape', () async {
      answer = (call) => {'valueId': 'v', 'dataType': 'float32', 'shape': [2, 2]};
      await OrtValue.fromList([[1.0, 2.0], [3.0, 4.0]], [2, 2]);
      expect((calls.last.arguments['data'] as Float32List).length, 4);
      await expectLater(OrtValue.fromList([1.0, 2.0, 3.0], [2, 2]), throwsA(isA<ArgumentError>().having((e) => e.message, 'message', contains('mismatch'))));
      await expectLater(OrtValue.fromList(Float32List(3), [2]), throwsA(isA<ArgumentError>()));
    });

    test('bad input is refused before anything is sent to the platform', () async {
      final before = calls.length;
      await expectLater(OrtValue.fromList([], [0]), throwsA(isA<ArgumentError>()));
      await expectLater(OrtValue.fromList([[]], [0]), throwsA(isA<ArgumentError>()));
      await expectLater(OrtValue.fromList([1.0], [-1]), throwsA(isA<ArgumentError>().having((e) => e.message, 'message', contains('negative'))));
      await expectLater(OrtValue.fromList([DateTime(2020)], [1]), throwsA(isA<ArgumentError>()));
      await expectLater(OrtValue.fromList('text', [4]), throwsA(isA<ArgumentError>()));
      await expectLater(OrtValue.fromList(null, [1]), throwsA(isA<ArgumentError>()));
      expect(calls.length, before);
    });

    test('a list of 64-bit doubles is sent as 32-bit floats, the type the runtime takes', () async {
      answer = (call) => {'valueId': 'v', 'dataType': 'float32', 'shape': [2]};
      await OrtValue.fromList(Float64List.fromList([1.5, 2.5]), [2]);
      expect(calls.last.arguments['sourceType'], 'float32');
      expect(calls.last.arguments['data'], isA<Float32List>());
    });

    test('a tensor with no elements is allowed when the shape says zero', () async {
      answer = (call) => {'valueId': 'v', 'dataType': 'float32', 'shape': [0]};
      final v = await OrtValue.fromList(Float32List(0), [0]);
      expect(v.shape, [0]);
    });

    test('an answer with a data type this plugin does not know is an error', () {
      expect(() => OrtValue.fromMap({'valueId': 'v', 'dataType': 'float128', 'shape': [1]}), throwsA(isA<ArgumentError>().having((e) => e.message, 'message', contains('float128'))));
      expect(OrtValue.fromMap({'valueId': 'v', 'dataType': 'bfloat16'}).shape, isEmpty);
    });

    test('data comes back in the shape of the tensor, flat or nested', () async {
      answer = (call) => switch (call.method) {
            'createOrtValue' => {'valueId': 'v', 'dataType': 'int32', 'shape': [2, 3]},
            'getOrtValueData' => {'data': [1, 2, 3, 4, 5, 6]},
            _ => null,
          };
      final v = await OrtValue.fromList(Int32List(6), [2, 3]);
      expect(await v.asList(), [[1, 2, 3], [4, 5, 6]]);
      expect(await v.asFlattenedList(), [1, 2, 3, 4, 5, 6]);
    });

    test('a 3 dimensional tensor is nested three deep', () async {
      answer = (call) => switch (call.method) {
            'createOrtValue' => {'valueId': 'v', 'dataType': 'int32', 'shape': [2, 1, 2]},
            _ => {'data': [1, 2, 3, 4]},
          };
      final v = await OrtValue.fromList(Int32List(4), [2, 1, 2]);
      expect(await v.asList(), [[[1, 2]], [[3, 4]]]);
    });

    test('data that does not fit the shape is an error, and a scalar stays flat', () async {
      answer = (call) => switch (call.method) {
            'createOrtValue' => {'valueId': 'v', 'dataType': 'int32', 'shape': [2, 2]},
            _ => {'data': [1, 2, 3]},
          };
      final v = await OrtValue.fromList(Int32List(4), [2, 2]);
      await expectLater(v.asList(), throwsA(isA<ArgumentError>()));
      expect(await v.asFlattenedList(), [1, 2, 3], reason: 'flat data is given as the platform has it');
    });

    test('booleans that a platform keeps as 0 and 1 are given back as booleans', () async {
      answer = (call) => switch (call.method) {
            'createOrtValue' => {'valueId': 'v', 'dataType': 'bool', 'shape': [3]},
            _ => {'data': [1, 0, 1]},
          };
      final v = await OrtValue.fromList([true, false, true], [3]);
      expect(await v.asList(), [true, false, true]);
      expect(await v.asFlattenedList(), [true, false, true]);
    });

    test('data that is not a list (a typed list from the platform) is read too', () async {
      answer = (call) => switch (call.method) {
            'createOrtValue' => {'valueId': 'v', 'dataType': 'float32', 'shape': [2]},
            _ => {'data': Float32List.fromList([1, 2])},
          };
      final v = await OrtValue.fromList(Float32List(2), [2]);
      expect(await v.asFlattenedList(), [1.0, 2.0]);
    });

    test('conversion and release use the id and the lower case name of the type', () async {
      answer = (call) => {'valueId': 'v2', 'dataType': 'float16', 'shape': [1]};
      final v = await OrtValue.fromList(Float32List(1), [1]);
      final h = await v.to(OrtDataType.float16);
      expect(calls.last.method, 'convertOrtValue');
      expect(calls.last.arguments, {'valueId': 'v2', 'targetType': 'float16'});
      expect(h.dataType, OrtDataType.float16);
      await h.dispose();
      expect(calls.last.method, 'releaseOrtValue');
      expect(calls.last.arguments, {'valueId': 'v2'});
    });
  });

  group('running', () {
    test('inputs go as ids, outputs come back as values, and the run is announced at the start and at the end', () async {
      answer = (call) => switch (call.method) {
            'createSession' => session(),
            'createOrtValue' => {'valueId': 'in1', 'dataType': 'float32', 'shape': [1]},
            'runInference' => {'y': ['out1', 'float32', [1]]},
            _ => null,
          };
      final s = await ort.createSession('/m');
      final input = await OrtValue.fromList(Float32List(1), [1]);
      final events = <bool>[];
      OrtSession.onRun = (session, running) => events.add(running);
      addTearDown(() => OrtSession.onRun = null);
      final out = await s.run({'x': input}, options: OrtRunOptions(logSeverityLevel: 2));
      expect(events, [true, false]);
      expect(calls.last.arguments, {'sessionId': 's1', 'inputs': {'x': {'valueId': 'in1'}}, 'runOptions': {'logSeverityLevel': 2}});
      expect(out.keys, ['y']);
      expect(out['y']!.id, 'out1');
    });

    test('a run that fails is reported as ended too, and the native error reaches the caller with its code', () async {
      answer = (call) {
        if (call.method == 'createSession') return session();
        throw PlatformException(code: 'INFERENCE_ERROR', message: 'bad shape');
      };
      final s = await ort.createSession('/m');
      final events = <bool>[];
      OrtSession.onRun = (session, running) => events.add(running);
      addTearDown(() => OrtSession.onRun = null);
      await expectLater(s.run({}), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'INFERENCE_ERROR')));
      expect(events, [true, false]);
    });

    test('a run with no outputs gives no values, and an output that is malformed is an error', () async {
      answer = (call) => call.method == 'createSession' ? session() : <Object?, Object?>{};
      final s = await ort.createSession('/m');
      expect(await s.run({}), isEmpty);
      answer = (call) => call.method == 'createSession' ? session() : {'y': ['id', 'notatype', <int>[]]};
      await expectLater(s.run({}), throwsA(isA<ArgumentError>()));
    });

    test('profiling gives milliseconds and kernel counts, and null where the platform has none', () async {
      answer = (call) => switch (call.method) {
            'createSession' => session(),
            'endProfiling' => {'CPUExecutionProvider': {'ms': 12, 'kernels': 3.0}},
            _ => null,
          };
      final s = await ort.createSession('/m');
      final p = (await s.endProfiling())!;
      expect(p['CPUExecutionProvider']!.ms, 12.0);
      expect(p['CPUExecutionProvider']!.kernels, 3);
      answer = (call) => call.method == 'createSession' ? session() : throw MissingPluginException();
      await expectLater(s.endProfiling(), throwsA(isA<MissingPluginException>()), reason: 'only an unimplemented method of the Dart interface is null; a missing native one is an error');
    });

    test('closing says which session', () async {
      answer = (call) => session();
      final s = await ort.createSession('/m');
      await s.close();
      expect(calls.last.method, 'closeSession');
      expect(calls.last.arguments, {'sessionId': 's1'});
    });
  });

  group('sessions from a bundled model', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('ort_asset_test');
      PathProviderPlatform.instance = _TempPaths(temp.path);
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = String.fromCharCodes(message!.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes));
        if (key == 'assets/model.onnx') return ByteData.sublistView(Uint8List.fromList([1, 2, 3, 4]));
        return null;
      });
    });

    tearDown(() async {
      messenger.setMockMessageHandler('flutter/assets', null);
      await temp.delete(recursive: true);
    });

    test('the asset is written to the temporary folder under its file name, without a leftover temporary file', () async {
      answer = (call) => session();
      await ort.createSessionFromAsset('assets/model.onnx');
      final path = '${temp.path}/model.onnx';
      expect((calls.single.arguments as Map)['modelPath'], path);
      expect(File(path).readAsBytesSync(), [1, 2, 3, 4]);
      expect(File('$path.tmp').existsSync(), isFalse);
    });

    test('an asset that is not there is an error and leaves no file', () async {
      await expectLater(ort.createSessionFromAsset('assets/missing.onnx'), throwsA(anything));
      expect(calls, isEmpty);
      expect(Directory(temp.path).listSync(), isEmpty);
    });

    test('a file already there is used as it is: the asset is not written again', () async {
      File('${temp.path}/model.onnx').writeAsBytesSync([9, 9]);
      answer = (call) => session();
      await ort.createSessionFromAsset('assets/model.onnx');
      expect(File('${temp.path}/model.onnx').readAsBytesSync(), [9, 9]);
    });

    test('a file that is there but cannot be loaded is written again from the asset, and the load is tried once more', () async {
      File('${temp.path}/model.onnx').writeAsBytesSync([9, 9]);
      var tries = 0;
      answer = (call) {
        if (++tries == 1) throw PlatformException(code: 'ORT_INVALID_PROTOBUF', message: 'damaged');
        return session();
      };
      final s = await ort.createSessionFromAsset('assets/model.onnx');
      expect(s.id, 's1');
      expect(tries, 2);
      expect(File('${temp.path}/model.onnx').readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('a second failure after the retry reaches the caller', () async {
      File('${temp.path}/model.onnx').writeAsBytesSync([9, 9]);
      answer = (call) => throw PlatformException(code: 'ORT_INVALID_PROTOBUF', message: 'still damaged');
      await expectLater(ort.createSessionFromAsset('assets/model.onnx'), throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'still damaged')));
      expect(calls, hasLength(2));
    });

    test('a failure that new bytes cannot fix is not retried, and the cached file stays', () async {
      for (final code in ['SESSION_OPTIONS_ERROR', 'INVALID_PROVIDER', 'PROVIDER_ERROR', 'ENV_NOT_INITIALIZED']) {
        calls.clear();
        File('${temp.path}/model.onnx').writeAsBytesSync([9, 9]);
        answer = (call) => throw PlatformException(code: code);
        await expectLater(ort.createSessionFromAsset('assets/model.onnx'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', code)));
        expect(calls, hasLength(1), reason: code);
        expect(File('${temp.path}/model.onnx').readAsBytesSync(), [9, 9], reason: code);
      }
    });

    test('a file that was just written from the asset is not written and tried a second time when it fails', () async {
      answer = (call) => throw PlatformException(code: 'ORT_ERROR', message: 'no');
      await expectLater(ort.createSessionFromAsset('assets/model.onnx'), throwsA(isA<PlatformException>()));
      expect(calls, hasLength(1));
    });

    test('only the last part of the asset path is the file name', () async {
      answer = (call) => session();
      messenger.setMockMessageHandler('flutter/assets', (message) async => ByteData.sublistView(Uint8List.fromList([7])));
      await ort.createSessionFromAsset('packages/some_pkg/assets/deep/m.onnx');
      expect((calls.single.arguments as Map)['modelPath'], '${temp.path}/m.onnx');
    });
  });

  group('the platform interface', () {
    test('a platform that does not implement a call says so, instead of returning something', () async {
      final bare = _Bare();
      FlutterOnnxruntimePlatform.instance = bare;
      await expectLater(ort.getAvailableProviders(), throwsA(isA<UnimplementedError>()));
      await expectLater(ort.getRuntimeInfo(), throwsA(isA<UnimplementedError>()));
      // (chooseRuntime of the interface is not async: it throws at the call, not in the future it would give)
      expect(() => ort.chooseRuntime('x'), throwsA(isA<UnimplementedError>()));
      await expectLater(ort.createSession('x'), throwsA(isA<UnimplementedError>()));
    });

    test('a profiling call a platform does not implement is null, which is what "cannot say" means', () async {
      final fake = _Sessions();
      FlutterOnnxruntimePlatform.instance = fake;
      final s = await ort.createSession('x');
      expect(await s.endProfiling(), isNull);
    });

    test('an object that is not a platform cannot be installed as one', () {
      expect(() => FlutterOnnxruntimePlatform.instance = _NotVerified(), throwsA(anything));
    });
  });
}

class _Bare extends FlutterOnnxruntimePlatform {}

class _Sessions extends FlutterOnnxruntimePlatform {
  @override
  Future<Map<String, dynamic>> createSession(String modelPath, {Map<String, dynamic>? sessionOptions}) async => {'sessionId': 'z'};
}

class _NotVerified implements FlutterOnnxruntimePlatform {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// What these tests cannot reach: everything native. The "unconstructed std::set" crash in the Linux worker-thread layer (docs/ai-state.md,
// "What is messy") happens when a session with `ownThread` is made and used; it needs the Linux plugin and a libonnxruntime.so, which the
// Dart VM does not load. A test for it has to be a native one: load the built plugin (build/linux/.../libflutter_onnxruntime_plugin.so)
// through an integration_test on a Linux desktop (`flutter test integration_test -d linux`), make a session of a tiny model with
// OrtSessionOptions(ownThread: true, lowPriority: true), run it a few times, close it, and check the app is still alive; and the same
// for a session made without it, and for a run that arrives while another is waiting.
