import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/device_memory.dart';
import 'package:notes/images/picture_edit.dart';
import 'package:notes/images/subject_service.dart';
import 'package:notes/llm/chat_models.dart';
import 'package:notes/llm/model_memory.dart';
import 'package:notes/llm/onnx_chat_provider.dart';
import 'package:notes/screens/model_disk_use.dart';
import 'package:path/path.dart' as p;

class _Fake {
  final String name;
  final int mb;
  bool loaded;
  bool idle;
  int unloads = 0;
  late final ModelHandle handle = ModelHandle(name: name, residentMb: () => mb, isLoaded: () => loaded, isIdle: () => idle, unload: () async {
    loaded = false;
    unloads++;
  });
  _Fake(this.name, this.mb, {this.loaded = true, this.idle = true});
}

class _FakeSubject implements SubjectModel {
  @override
  Future<Float32List> run(Float32List input) async => Float32List(subjectModelSide * subjectModelSide);

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('usable memory on Android', () {
    test('the rule: six tenths at most, the heap class as a floor over four tenths', () {
      expect(androidUsableMb(4000, 512), 1600); // (4 GB phone, small heap class: four tenths)
      expect(androidUsableMb(4000, 3000), 2400); // (a big class cannot lift it over six tenths)
      expect(androidUsableMb(8000, 1024), 3200);
      expect(androidUsableMb(8000, 4000), 4000); // (the class is above four tenths and below six)
    });

    test('it is asked on the channel, and a 4 GB phone is not offered the 4 GB model', () async {
      const channel = MethodChannel('test/device');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'memory');
        return {'totalMb': 4000, 'largeClassMb': 512};
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      expect(await androidUsableRamMb(channel: channel), 1600);

      final root = await Directory.systemTemp.createTemp('chat');
      addTearDown(() => root.delete(recursive: true));
      final provider = OnnxChatProvider(ram: () => androidUsableRamMb(channel: channel), modelsRoot: () async => root);
      await provider.load();
      final big = ChatModelSpec.all.firstWhere((s) => s.minRamMb == 4000);
      final small = ChatModelSpec.all.firstWhere((s) => s.minRamMb == 2500);
      final options = {for (final o in provider.modelOptions) o.id: o};
      expect(options[big.id]!.supported, isFalse);
      expect(options[small.id]!.supported, isFalse); // (1600 MB is under 2500 too)
    });

    test('without an answer from the app there is none (the caller falls back)', () async {
      expect(await androidUsableRamMb(channel: const MethodChannel('test/none')), isNull);
    });
  });

  group('the coordinator', () {
    ModelMemoryCoordinator coordinator(int usable, List<_Fake> models) {
      final c = ModelMemoryCoordinator(usable: () async => usable);
      for (final m in models) {
        c.register(m.handle);
      }
      return c;
    }

    test('lets go of idle models, the largest first, until the new one fits', () async {
      final a = _Fake('a', 300), b = _Fake('b', 900), c = _Fake('c', 500);
      final newcomer = _Fake('new', 800, loaded: false);
      final co = coordinator(2000, [a, b, c, newcomer]); // (budget 1400: 1700 loaded + 800 new)
      await co.reserve(newcomer.handle, 800);
      expect(b.unloads, 1); // (the largest goes first: 800 + 800 is still over 1400)
      expect(c.unloads, 1); // (then the next: 300 + 800 fits)
      expect(a.unloads, 0);
      expect(b.loaded, isFalse);
    });

    test('goes on to the next largest when one is not enough', () async {
      final a = _Fake('a', 300), b = _Fake('b', 400), c = _Fake('c', 500);
      final newcomer = _Fake('new', 1000, loaded: false);
      final co = coordinator(2000, [a, b, c, newcomer]); // (budget 1400)
      await co.reserve(newcomer.handle, 1000);
      expect([c.unloads, b.unloads, a.unloads], [1, 1, 0]); // (1200 + 1000 > 1400; 700 + 1000 > 1400; 300 + 1000 fits)
    });

    test('never lets go of a model that is busy, and loads anyway', () async {
      final busy = _Fake('busy', 900, idle: false), idle = _Fake('idle', 200);
      final newcomer = _Fake('new', 800, loaded: false);
      final co = coordinator(2000, [busy, idle, newcomer]);
      await co.reserve(newcomer.handle, 800);
      expect(busy.unloads, 0);
      expect(busy.loaded, isTrue);
      expect(idle.unloads, 1);
    });

    test('lets nothing go when it fits, and the model asking is not counted twice', () async {
      final a = _Fake('a', 300), me = _Fake('me', 800);
      final co = coordinator(2000, [a, me]);
      await co.reserve(me.handle, 800);
      expect(a.unloads, 0);
    });

    test('the memory pressure lets go of every idle model and of no busy one', () async {
      final a = _Fake('a', 100), b = _Fake('b', 100, idle: false), c = _Fake('c', 100), off = _Fake('off', 100, loaded: false);
      final co = coordinator(100000, [a, b, c, off]);
      await co.onMemoryPressure();
      expect([a.unloads, b.unloads, c.unloads, off.unloads], [1, 0, 1, 0]);
    });

    test('a device whose memory is not known holds nothing back', () async {
      final a = _Fake('a', 300);
      final co = ModelMemoryCoordinator(usable: () async => null)..register(a.handle);
      await co.reserve(_Fake('new', 99999, loaded: false).handle, 99999);
      expect(a.unloads, 0);
    });

    test('a service joined to it is let go on pressure', () async {
      final root = await Directory.systemTemp.createTemp('subject');
      addTearDown(() => root.delete(recursive: true));
      final s = SubjectService(model: (_) => _FakeSubject(), checksum: null, modelDirectory: () async => Directory(p.join(root.path, 'subject')), download: (url, path, progress) async => File(path).writeAsBytes([1]));
      await s.install();
      final co = ModelMemoryCoordinator(usable: () async => 100000);
      s.joinMemory(co, 'subject');
      expect(co.loadedMb, 0);
      final found = await s.find(RgbaPicture.filled(8, 8, 1, 2, 3));
      expect(found, isNotNull);
      expect(s.loadedInMemory, isTrue);
      expect(co.loadedMb, greaterThan(0));
      await co.onMemoryPressure();
      expect(s.loadedInMemory, isFalse);
      expect(co.loadedMb, 0);
    });
  });

  group('the disk use in the settings', () {
    testWidgets('shows the total and Remove, after a yes, deletes the files', timeout: const Timeout(Duration(seconds: 40)), (tester) async {
      final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('disk')))!;
      addTearDown(() => root.delete(recursive: true));
      final folder = Directory(p.join(root.path, 'subject'));
      final s = SubjectService(model: (_) => _FakeSubject(), checksum: null, modelDirectory: () async => folder, download: (url, path, progress) async {});
      await tester.runAsync(() async {
        await folder.create(recursive: true);
        await File(p.join(folder.path, SubjectService.fileName)).writeAsBytes(Uint8List(3 << 20));
        await s.load();
      });
      expect(s.installed, isTrue);
      await tester.runAsync(() => tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ModelDiskUse(models: [(name: 'Subjects in pictures', service: s)]))))));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(find.textContaining('3 MB in all'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('model-disk-remove-Subjects in pictures')));
      await tester.pump();
      expect(await tester.runAsync(folder.exists), isTrue); // (asked first: nothing is deleted yet)
      await tester.tap(find.byKey(const ValueKey('model-disk-yes-Subjects in pictures')));
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(await tester.runAsync(folder.exists), isFalse);
      expect(find.textContaining('0 KB in all'), findsOneWidget);
    });
  });
}
