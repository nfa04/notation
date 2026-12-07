import 'dart:async';
import 'dart:io';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/llm/accelerator_plans.dart';
import 'package:notes/ink/glm_ocr.dart' show glmHidden;
import 'package:notes/ink/onnx_glm_ocr.dart' show glmVisionShapeOk;
import 'package:notes/llm/onnx_session.dart' show migraphxCacheDirKey, onnxOptionsFor;
import 'package:notes/llm/warm_session.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// An answer in the tests: only what it stands for is looked at.
class _Shape implements OrtValue {
  final String what;
  _Shape(this.what);
  @override
  Future<void> dispose() async {}
  @override
  List<int> get shape => const [1];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late List<String> log;
  late Completer<void> plan; // the accelerator finishes its plan when this completes

  WarmSession make({bool processorWorks = true, bool acceleratorWorks = true, Duration grace = const Duration(milliseconds: 30), bool waitForPlan = false}) =>
      WarmSession.test(
        grace: grace,
        waitForPlan: waitForPlan,
        accelerated: () async => WarmEngine((_) async {
          log.add('accelerator starts');
          await plan.future;
          if (!acceleratorWorks) throw StateError('refused');
          log.add('accelerator done');
          return <String, OrtValue>{};
        }, () async => log.add('accelerator closed')),
        processor: () async => WarmEngine((_) async {
          if (!processorWorks) throw StateError('no operator');
          log.add('processor');
          return <String, OrtValue>{};
        }, () async => log.add('processor closed')),
      );

  Future<Map<String, OrtValue>> go(WarmSession s, String key) => s.run(() async => <String, OrtValue>{}, key: key);

  setUp(() {
    log = [];
    plan = Completer<void>();
  });

  test('a size without a plan is read on the processor while the accelerator makes the plan, then the accelerator is used', () async {
    final s = make();
    await go(s, 'a');
    expect(log, ['accelerator starts', 'processor']);
    expect(s.compiling, 'a');
    plan.complete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(s.ready, {'a'});
    expect(s.compiling, isNull);
    log.clear();
    await go(s, 'a');
    expect(log, ['accelerator starts', 'accelerator done']); // (the plan is there: no processor)
  });

  test('waiting for the plan (QNN on a phone): the processor is not opened beside the compile, only when the accelerator fails', () async {
    final s = make(waitForPlan: true);
    final reading = go(s, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 100)); // (well past the grace)
    expect(log, ['accelerator starts']);
    plan.complete();
    await reading;
    expect(log, ['accelerator starts', 'accelerator done']);

    log.clear();
    plan = Completer<void>();
    final failing = make(waitForPlan: true, acceleratorWorks: false);
    final second = go(failing, 'b');
    plan.complete();
    await second;
    expect(log, ['accelerator starts', 'processor']);
  });

  test('a plan that is on disk is used at once, with no reading on the processor', () async {
    plan.complete();
    final s = make();
    await go(s, 'a');
    expect(log, ['accelerator starts', 'accelerator done']);
  });

  test('another size meanwhile is read on the processor, and gets its own plan afterwards, one at a time', () async {
    final s = make();
    await go(s, 'a');
    log.clear();
    await go(s, 'b'); // (a is still being planned)
    expect(log, ['processor']);
    plan.complete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    log.clear();
    await go(s, 'b'); // (nothing is being planned: b is tried, and its plan is quick here)
    expect(log, ['accelerator starts', 'accelerator done']);
    expect(s.ready, {'a', 'b'});
  });

  test('an accelerator that refuses is given up, and the processor does it', () async {
    final s = make(acceleratorWorks: false);
    plan.complete();
    await go(s, 'a');
    expect(log, ['accelerator starts', 'processor']);
    log.clear();
    await go(s, 'a');
    expect(log, ['processor']);
  });

  test('when the processor cannot run the model at all, the plan is waited for', () async {
    final s = make(processorWorks: false);
    Timer(const Duration(milliseconds: 100), plan.complete);
    await go(s, 'a');
    expect(log, ['accelerator starts', 'accelerator done']);
  });

  group('an answer of the wrong shape (MIGraphX: the first run of a session answered with the plan of another size)', () {
    // (accept is asked of the accelerator's answers only: [bad] of them are refused, the later ones taken)
    bool Function(Map<String, OrtValue>) refusing(int bad) {
      var seen = 0;
      return (_) => ++seen > bad;
    }

    test('is run again on the accelerator, and only the right answer makes the size ready', () async {
      plan.complete();
      final s = make();
      await s.run(() async => <String, OrtValue>{}, key: 'a', accept: refusing(1));
      expect(log, ['accelerator starts', 'accelerator done', 'accelerator starts', 'accelerator done']);
      expect(s.ready, {'a'});
      expect(s.loaded, 'a');
    });

    test('when the second run has to make the plan, the processor reads meanwhile (the size is not taken as ready)', () async {
      var runs = 0;
      final stale = Completer<void>();
      final session = WarmSession.test(
        grace: const Duration(milliseconds: 30),
        accelerated: () async => WarmEngine((_) async {
          runs++;
          if (runs == 1) {
            stale.complete();
            return <String, OrtValue>{}; // (at once: the plan on disk, of another size)
          }
          await plan.future; // (making the plan of this size)
          return <String, OrtValue>{};
        }, () async {}),
        processor: () async => WarmEngine((_) async {
          log.add('processor');
          return <String, OrtValue>{};
        }, () async {}),
      );
      await session.run(() async => <String, OrtValue>{}, key: 'a', accept: refusing(1));
      expect(stale.isCompleted, isTrue);
      expect(log, ['processor']);
      expect(session.ready, isEmpty);
      expect(session.compiling, 'a');
      plan.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(session.ready, {'a'});
    });

    test('refused twice, the accelerator is given up and the processor reads', () async {
      plan.complete();
      final s = make();
      await s.run(() async => <String, OrtValue>{}, key: 'a', accept: refusing(2));
      expect(log.last, 'processor');
      expect(s.ready, isEmpty);
      log.clear();
      await s.run(() async => <String, OrtValue>{}, key: 'a', accept: refusing(0));
      expect(log, ['processor']);
    });
  });

  test('while a plan is being made, a size that has its plan is read on the processor (it would wait behind the plan)', () async {
    final s = make();
    plan.complete();
    await go(s, 'a'); // (a is ready)
    plan = Completer<void>();
    await go(s, 'b'); // (b is being planned)
    expect(s.compiling, 'b');
    log.clear();
    await go(s, 'a');
    expect(log, ['processor']);
    plan.complete();
  });

  group('one session per size (MIGraphX)', () {
    late Set<String> marked; // the sizes with a ready mark
    late List<String> resets, opened, closed;
    var onAccelerator = true;
    var acceleratorWorks = true;
    var markWorks = true; // (false: the folder holds no plan file, so the mark is refused)
    late Map<String, Set<String>> files; // the plan files of each folder
    late Map<String, Set<String>> madeByRun; // plan files a run of a size leaves behind (a plan made live)
    Completer<void>? isReadyGate;
    final events = <String>[]; // opens and closes of the accelerated sessions, in order

    WarmSession sized({int maxOpen = 2, Duration cooldown = const Duration(minutes: 10), Duration slowLoad = const Duration(seconds: 60)}) => WarmSession.testSized(
          maxOpen: maxOpen,
          cooldown: cooldown,
          slowLoad: slowLoad,
          planFiles: (k) async => {...?files[k]},
          accelerated: (key) async {
            opened.add(key);
            events.add('open $key');
            return WarmEngine((_) async {
              log.add('accelerator $key');
              if (!acceleratorWorks) throw StateError('refused');
              await plan.future;
              files[key] = {...?files[key], ...?madeByRun[key]};
              return {'run': _Shape('right')};
            }, () async {
              closed.add(key);
              events.add('close $key');
            }, onAccelerator: onAccelerator);
          },
          processor: () async => WarmEngine((_) async {
            log.add('processor');
            return {'run': _Shape('right')};
          }, () async => log.add('processor closed')),
          isReady: (k) async {
            await isReadyGate?.future;
            return marked.contains(k);
          },
          markReady: (k) async {
            if (!markWorks) return false;
            marked.add(k);
            return true;
          },
          reset: (k) async {
            resets.add(k);
            marked.remove(k);
          },
        );

    bool right(Map<String, OrtValue> o) => (o['run']! as _Shape).what == 'right';
    Future<void> at(WarmSession s, String key, {bool Function(Map<String, OrtValue>)? accept}) async => (await s.run(() async => <String, OrtValue>{}, key: key, accept: accept ?? right));
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    setUp(() {
      marked = {};
      resets = [];
      opened = [];
      closed = [];
      onAccelerator = true;
      acceleratorWorks = true;
      markWorks = true;
      events.clear();
      files = {};
      madeByRun = {};
      isReadyGate = null;
      plan.complete(); // (loading is quick unless a test makes it wait)
    });

    test('a size that is not READY is read on the processor and the accelerator is never opened (nothing is compiled live)', () async {
      final s = sized();
      await at(s, '10x16');
      await at(s, '10x16');
      expect(log, ['processor', 'processor']);
      expect(opened, isEmpty);
    });

    test('a READY size not open yet is loaded in the background while the processor answers; then the accelerator answers', () async {
      marked.add('10x16');
      final s = sized();
      await at(s, '10x16');
      expect(log, contains('processor'));
      await settle();
      expect(opened, ['10x16']);
      expect(s.open, ['10x16']);
      log.clear();
      await at(s, '10x16');
      expect(log, ['accelerator 10x16']);
      expect(s.lastOnAccelerator, isTrue);
    });

    test('while the plan loads, other readings of the size go to the processor, not to wait for it', () async {
      marked.add('10x16');
      plan = Completer<void>();
      final s = sized();
      await at(s, '10x16'); // (starts the load)
      await settle();
      log.clear();
      await at(s, '10x16');
      expect(log, ['processor']);
      plan.complete();
      await settle();
      log.clear();
      await at(s, '10x16');
      expect(log, ['accelerator 10x16']);
    });

    test('each size has a session of its own; at most two are open, the least recently used is closed', () async {
      marked.addAll({'a', 'b', 'c', 'd'});
      final s = sized();
      for (final k in ['a', 'b']) {
        await at(s, k);
        await settle();
      }
      expect(s.open, ['a', 'b']);
      await at(s, 'a'); // (a is the most recent now)
      await at(s, 'c');
      await settle();
      expect(closed, ['b']);
      expect(s.open, ['a', 'c']);
      await at(s, 'd');
      await settle();
      expect(closed, ['b', 'a']);
      expect(s.open, ['c', 'd']);
    });

    test('an accelerated answer of the wrong shape: the plan is thrown away (not READY), the processor answers, and it stays so', () async {
      marked.add('a');
      final s = sized();
      await at(s, 'a');
      await settle();
      log.clear();
      final out = await s.run(() async => <String, OrtValue>{}, key: 'a', accept: (_) => false);
      expect(log, ['accelerator a', 'processor']);
      expect(out, isNotNull);
      expect(resets, ['a']);
      expect(marked, isEmpty);
      expect(closed, ['a']);
      log.clear();
      await at(s, 'a');
      expect(log, ['processor']);
    });

    test('an accelerator that fails is left alone for the cool-down, then tried again', () async {
      marked.add('a');
      final s = sized(cooldown: const Duration(milliseconds: 80));
      acceleratorWorks = false;
      await at(s, 'a');
      await settle();
      expect(log.where((l) => l == 'accelerator a'), hasLength(1));
      log.clear();
      await at(s, 'a');
      expect(log, ['processor']); // (within the cool-down)
      expect(marked, {'a'}); // (a failure is not a wrong plan)
      await Future<void>.delayed(const Duration(milliseconds: 100));
      acceleratorWorks = true;
      log.clear();
      await at(s, 'a');
      await settle();
      await at(s, 'a');
      expect(log, contains('accelerator a'));
    });

    test('prepare makes the plan in its own session, marks READY only after a checked run, and keeps the session', () async {
      plan = Completer<void>();
      final s = sized();
      final making = s.prepare('a', () async => <String, OrtValue>{}, accept: right);
      await settle();
      expect(s.compiling, 'a');
      expect(marked, isEmpty);
      expect(resets, ['a']); // (a folder without the mark is emptied first)
      await at(s, 'a'); // (reading meanwhile: the processor)
      expect(log, ['accelerator a', 'processor']);
      plan.complete();
      await making;
      expect(s.compiling, isNull);
      expect(marked, {'a'});
      expect(s.open, ['a']);
      log.clear();
      await at(s, 'a');
      expect(log, ['accelerator a']);
    });

    test('other READY sizes keep being read on the accelerator while a plan is made', () async {
      marked.add('b');
      final s = sized();
      await at(s, 'b');
      await settle();
      plan = Completer<void>();
      final making = s.prepare('a', () async => <String, OrtValue>{}, accept: right);
      await settle();
      log.clear();
      // (b's run waits for the same completer in this stand-in; what matters is that it is sent to the accelerator, not the processor)
      final reading = at(s, 'b');
      await settle();
      expect(log, ['accelerator b']);
      plan.complete();
      await reading;
      await making;
    });

    test('a session that fell back to the processor is not an accelerator: nothing is marked READY, the folder is emptied', () async {
      onAccelerator = false;
      final s = sized();
      await expectLater(s.prepare('a', () async => <String, OrtValue>{}, accept: right), throwsStateError);
      expect(marked, isEmpty);
      expect(resets.last, 'a');
      expect(s.open, isEmpty);
      expect(s.compiling, isNull);
    });

    test('a plan whose answer has the wrong shape is not marked READY', () async {
      final s = sized();
      await expectLater(s.prepare('a', () async => <String, OrtValue>{}, accept: (_) => false), throwsStateError);
      expect(marked, isEmpty);
    });

    test('a size that is READY already is only checked by prepare, not emptied', () async {
      marked.add('a');
      final s = sized();
      await s.prepare('a', () async => <String, OrtValue>{}, accept: right);
      expect(resets, isEmpty);
      expect(marked, {'a'});
    });

    test('one plan at a time', () async {
      plan = Completer<void>();
      final s = sized();
      final first = s.prepare('a', () async => <String, OrtValue>{}, accept: right);
      await settle();
      await expectLater(s.prepare('b', () async => <String, OrtValue>{}, accept: right), throwsStateError);
      plan.complete();
      await first;
    });

    test('a model of one size has the key of an empty name', () async {
      marked.add('one');
      final s = sized();
      await s.run(() async => <String, OrtValue>{}, accept: right);
      await settle();
      expect(opened, ['one']);
    });

    test('a plan file that the load made new, or a slow load, means it was compiled live: the size is not READY any more', () async {
      marked.add('a');
      files['a'] = {'old.mxr'};
      madeByRun['a'] = {'new.mxr'}; // (a new ROCm names its plans differently: loading made one)
      final s = sized();
      await at(s, 'a');
      await settle();
      expect(resets, ['a']);
      expect(marked, isEmpty);
      expect(s.open, isEmpty);
      expect(s.ready, isEmpty);
      log.clear();
      await at(s, 'a');
      expect(log, ['processor']);
      // slow
      marked.add('b');
      plan = Completer<void>();
      final slow = sized(slowLoad: const Duration(milliseconds: 30));
      await at(slow, 'b');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      plan.complete();
      await settle();
      expect(marked, isNot(contains('b')));
      expect(slow.open, isEmpty);
    });

    test('a load that leaves the plan files as they were stays READY', () async {
      marked.add('a');
      files['a'] = {'p.mxr'};
      final s = sized();
      await at(s, 'a');
      await settle();
      expect(marked, {'a'});
      expect(s.open, ['a']);
      expect(s.ready, {'a'});
    });

    test('a mark that cannot be written (no plan file in the folder): prepare fails, the size is not READY and is not remembered as such', () async {
      markWorks = false;
      final s = sized();
      await expectLater(s.prepare('a', () async => <String, OrtValue>{}, accept: right), throwsA(isA<StateError>()));
      expect(marked, isEmpty);
      expect(s.ready, isEmpty);
      expect(s.open, isEmpty);
      expect(closed, ['a']);
      log.clear();
      await at(s, 'a');
      expect(log, ['processor']);
    });

    test('a READY size whose folder is gone is looked at again before a session is opened', () async {
      final s = sized();
      await s.prepare('a', () async => <String, OrtValue>{}, accept: right);
      expect(s.ready, {'a'});
      await s.close();
      final t = sized();
      marked.add('a');
      await at(t, 'a');
      await settle();
      expect(t.ready, {'a'});
      await t.close();
      final u = sized();
      marked.add('a');
      await at(u, 'a');
      await settle();
      expect(u.open, ['a']);
      marked.remove('a'); // (the folder vanishes; the session in memory goes)
      await u.close();
      final v = sized();
      opened.clear();
      await at(v, 'a');
      await settle();
      expect(opened, isEmpty);
      expect(v.ready, isEmpty);
    });

    test('closed while the folder is being looked at: no session is opened', () async {
      marked.add('a');
      isReadyGate = Completer<void>();
      final s = sized();
      final reading = at(s, 'a');
      await settle();
      final closing = s.close();
      isReadyGate!.complete();
      await reading;
      await closing;
      await settle();
      expect(opened, isEmpty);
      final w = sized();
      marked.add('a');
      isReadyGate = Completer<void>();
      final warming = w.warm('a', () async => <String, OrtValue>{});
      await settle();
      final closing2 = w.close();
      isReadyGate!.complete();
      expect(await warming, isFalse);
      await closing2;
      expect(opened, isEmpty);
    });

    test('the session that is let go of is closed (and its memory given back) before the next one is opened', () async {
      marked.addAll({'a', 'b', 'c'});
      final s = sized(maxOpen: 2);
      for (final k in ['a', 'b', 'c']) {
        await at(s, k);
        await settle();
      }
      expect(events, ['open a', 'open b', 'close a', 'open c']);
      expect(s.open, ['b', 'c']);
    });

    test('when every session is busy, no more than maxOpen are opened: the processor answers', () async {
      marked.addAll({'a', 'b', 'c'});
      final s = sized(maxOpen: 2);
      for (final k in ['a', 'b']) {
        await at(s, k);
        await settle();
      }
      plan = Completer<void>();
      final r1 = at(s, 'a'), r2 = at(s, 'b'); // (both runs wait on the accelerator: busy)
      await settle();
      log.clear();
      await at(s, 'c');
      await settle();
      expect(opened, ['a', 'b']);
      expect(s.open.length, 2);
      expect(log, ['processor']);
      plan.complete();
      await r1;
      await r2;
    });

    test('closing does not wait for a plan being made, and closes the open sessions', () async {
      marked.add('b');
      final s = sized();
      await at(s, 'b');
      await settle();
      plan = Completer<void>();
      unawaited(s.prepare('a', () async => <String, OrtValue>{}, accept: right).catchError((Object _) {}));
      await settle();
      await s.close().timeout(const Duration(seconds: 1));
      expect(closed, contains('b'));
      plan.complete();
    });
  });

  test('AcceleratorPlans: a folder for each size, READY only with the mark, old folders and the old list ignored', () async {
    final dir = Directory.systemTemp.createTempSync('plans');
    AcceleratorPlans.folderForTests = Directory('${dir.path}/migraphx');
    addTearDown(() {
      AcceleratorPlans.folderForTests = null;
      deleteTreeSync(dir);
    });
    final model = File('${dir.path}/vision-gpu.onnx')..writeAsStringSync('one');
    File('${dir.path}/migraphx/notation-plans.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"vision-gpu.onnx:3:0": ["8x8"]}');
    expect(await AcceleratorPlans.sizes(model.path), isEmpty); // (the legacy list counts for nothing)
    final folder = (await AcceleratorPlans.sizeFolder(model.path, '8x24', create: true))!;
    expect(p.basename(folder.path), '8x24');
    expect(p.basename(p.dirname(folder.path)), startsWith('vision-gpu.onnx-3-'));
    expect(p.basename(p.dirname(p.dirname(folder.path))), 'plans');
    File('${folder.path}/20e00-abc-0.mxr').writeAsStringSync('plan');
    expect(await AcceleratorPlans.isReady(model.path, '8x24'), isFalse); // (plan files, no mark: half way)
    expect(await AcceleratorPlans.markReady(model.path, '8x24'), isTrue);
    expect(await AcceleratorPlans.isReady(model.path, '8x24'), isTrue);
    expect(await AcceleratorPlans.isReady(model.path, '8x8'), isFalse);
    expect(await AcceleratorPlans.sizes(model.path), {'8x24'});
    await AcceleratorPlans.reset(model.path, '8x24');
    expect(await AcceleratorPlans.isReady(model.path, '8x24'), isFalse);
    expect(folder.listSync(), isEmpty);
    expect(AcceleratorPlans.sizeName(''), 'one');
    expect(AcceleratorPlans.sizeName('../x'), isNot(contains('/')));
    // (a new download of the file: its own folder, the old one is deleted when the new one gets a mark)
    expect(await AcceleratorPlans.markReady(model.path, '8x6'), isFalse); // (no plan file: no mark)
    expect(await AcceleratorPlans.isReady(model.path, '8x6'), isFalse);
    File('${(await AcceleratorPlans.sizeFolder(model.path, '8x6', create: true))!.path}/p.mxr').writeAsStringSync('plan');
    expect(await AcceleratorPlans.markReady(model.path, '8x6'), isTrue);
    final before = Directory('${dir.path}/migraphx/plans').listSync();
    expect(before, hasLength(1));
    model.writeAsStringSync('another download!');
    expect(await AcceleratorPlans.sizes(model.path), isEmpty);
    File('${(await AcceleratorPlans.sizeFolder(model.path, '8x6', create: true))!.path}/p.mxr').writeAsStringSync('plan');
    await AcceleratorPlans.markReady(model.path, '8x6');
    final after = Directory('${dir.path}/migraphx/plans').listSync();
    expect(after, hasLength(1));
    expect(after.single.path, isNot(before.single.path));
  });

  test('the cache folder given to the session reaches the provider options', () {
    final o = onnxOptionsFor(
      OrtSessionOptions(providerOptions: {
        OrtProvider.MIGRAPHX: {migraphxCacheDirKey: '/plans/x/10x16'}
      }),
      [OrtProvider.MIGRAPHX, OrtProvider.CPU],
    );
    expect(o.providerOptions?[OrtProvider.MIGRAPHX], {migraphxCacheDirKey: '/plans/x/10x16'});
  });

  test('the handwriting reader takes a vision answer only with the whole shape', () {
    expect(glmVisionShapeOk([40, glmHidden], 160, 40 * glmHidden), isTrue);
    expect(glmVisionShapeOk([20, glmHidden], 160, 40 * glmHidden), isFalse);
    expect(glmVisionShapeOk([glmHidden, 40], 160, 40 * glmHidden), isFalse); // (the same number of numbers, another layout)
    expect(glmVisionShapeOk([1, 40, glmHidden], 160, 40 * glmHidden), isTrue);
  });

  test('closing does not wait for a plan that is being made', () async {
    final s = make();
    await go(s, 'a');
    await s.close().timeout(const Duration(seconds: 1));
    expect(log, contains('processor closed'));
  });

  group('one session per size (CoreML with the input size fixed)', () {
    OrtValue patches(int n) => _Sized([n, 1176]);
    late List<String> events;
    late OneSizeAtATime sized;
    setUp(() {
      events = [];
      sized = OneSizeAtATime((name: '4*m', input: 'pixel_values', axis: 0), (size) async {
        events.add('open $size');
        return WarmEngine((inputs) async {
          events.add('run $size');
          return <String, OrtValue>{'features': _Shape('$size')};
        }, () async => events.add('close $size'));
      });
    });

    test('a session is opened for the size of the input, and kept while the size stays', () async {
      await sized.run({'pixel_values': patches(240)});
      await sized.run({'pixel_values': patches(240)});
      expect(events, ['open 240', 'run 240', 'run 240']);
      expect(sized.size, 240);
    });

    test('another size closes the open session first (each holds the whole model), then opens its own', () async {
      await sized.run({'pixel_values': patches(240)});
      await sized.run({'pixel_values': patches(960)});
      await sized.run({'pixel_values': patches(240)});
      expect(events, ['open 240', 'run 240', 'close 240', 'open 960', 'run 960', 'close 960', 'open 240', 'run 240']);
      await sized.close();
      expect(events.last, 'close 240');
      expect(sized.size, isNull);
    });

    test('a session that cannot be opened leaves none open, and the next run tries again', () async {
      var fail = true;
      final flaky = OneSizeAtATime((name: '4*m', input: 'pixel_values', axis: 0), (size) async {
        if (fail) throw StateError('CoreML refused');
        return WarmEngine((_) async => <String, OrtValue>{}, () async {});
      });
      await expectLater(flaky.run({'pixel_values': patches(240)}), throwsStateError);
      expect(flaky.size, isNull);
      fail = false;
      await flaky.run({'pixel_values': patches(240)});
      expect(flaky.size, 240);
    });

    test('an input the pin does not name is an error', () async {
      await expectLater(sized.run({'other': patches(240)}), throwsStateError);
    });
  });
}

/// An input of a given shape (only the shape is looked at).
class _Sized implements OrtValue {
  @override
  final List<int> shape;
  _Sized(this.shape);
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
