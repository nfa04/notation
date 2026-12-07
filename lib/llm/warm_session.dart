import 'dart:async';
import 'dart:io' show File, Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'accelerator_plans.dart';
import 'heap_trim.dart';
import 'onnx_session.dart';

/// What [WarmSession] runs a model with: a session, or a stand-in in tests.
class WarmEngine {
  final Future<Map<String, OrtValue>> Function(Map<String, OrtValue> inputs) run;
  final Future<void> Function() close;

  /// Whether the session really runs on an accelerator (false when it was opened for the processor, or the accelerator refused it and the
  /// runtime made it on the processor): nothing is marked ready from a run that was not.
  final bool onAccelerator;
  const WarmEngine(this.run, this.close, {this.onAccelerator = true});

  static WarmEngine of(OrtSession s) => WarmEngine((inputs) => s.run(inputs), s.close, onAccelerator: onnxSessionOnAccelerator(s));

  /// A model cut into parts that run one after the other (see tool/split_glm_vision.py), ONE PART OPEN AT A TIME: each is opened ([open]),
  /// run and closed before the next. On a phone the parts are there for memory: QNN's GPU backend holds about three times a part's weights
  /// (0.6 GB for 210 MB of 16-bit weights), and with the parts of the handwriting reader's vision network held together the app went
  /// past 3.3 GB and Android killed it. After the first time a part opens from its compiled file (see [openOnnxSession]), not compiled.
  ///
  /// Each part takes what it needs of the inputs and of the outputs of the parts before it; the last part's outputs are the answer. The
  /// values between parts are let go of here (the caller's inputs are not).
  ///
  /// A part the accelerator cannot run (it opens, and fails when run: QNN's GPU backend on a Snapdragon 865 with the rotary tables of the
  /// handwriting reader) is run on the processor, then and from then on ([open] with accelerate false); the others stay on the accelerator.
  static WarmEngine parts(List<String> paths, Future<OrtSession> Function(String path, bool accelerate) open) {
    final onProcessor = <int>{};
    return WarmEngine((inputs) async {
        final known = <String, OrtValue>{...inputs};
        final between = <OrtValue>[];
        Future<Map<String, OrtValue>> runPart(int i, bool accelerate) async {
          final part = await open(paths[i], accelerate);
          try {
            return await part.run({
              for (final name in part.inputNames) name: known[name] ?? (throw StateError('part ${i + 1} needs $name, which no part before it made')),
            });
          } finally {
            await part.close();
          }
        }

        try {
          for (var i = 0; i < paths.length; i++) {
            Map<String, OrtValue> out;
            if (onProcessor.contains(i)) {
              out = await runPart(i, false);
            } else {
              try {
                out = await runPart(i, true);
              } catch (e) {
                debugPrint('onnx: part ${i + 1} of ${paths.first.split('/').last}: the accelerator could not run it, the processor does from now on ($e)');
                onProcessor.add(i);
                out = await runPart(i, false);
              }
            }
            if (i == paths.length - 1) return out;
            known.addAll(out);
            between.addAll(out.values);
          }
          throw StateError('a model of no parts');
        } finally {
          for (final v in between) {
            await v.dispose();
          }
        }
      }, () async {});
  }
}


/// A model on an accelerator that works out a plan for each input size it meets (MIGraphX: minutes the first time, kept on disk for
/// the next), which must not make a reading wait. Two ways of working, by what the accelerator needs:
///
/// **One session per size** ([WarmSession._sized], MIGraphX). Each input size has a session of its own, opened with a plan folder of its
/// own ([AcceleratorPlans]), so that the first run of a session only ever loads its own size's plan (about 5 s for the handwriting
/// reader's network; no wrong-size answers, no second run). At most [maxOpen] of them are open at a time (the least recently used is
/// closed), beside the processor's session.
///  - A size is READY when its folder has the `ready` mark. Only [prepare] makes plans (the settings' button): it compiles a size in its
///    folder (minutes), checks the answer, and writes the mark.
///  - [run] never compiles. A size that is not READY, or whose accelerator failed lately, is read on the processor. A READY size whose
///    session is not open yet is opened and loaded in the background by this very picture's inputs while the processor answers it; once
///    loaded, the accelerator answers (and the processor's session stays for the sizes it has to read).
///  - [run]'s `accept` is a guard: an accelerated answer of the wrong shape clears that size's folder (it is not READY any more) and the
///    processor answers. A session that is not really on the accelerator (it fell back to the processor silently) is no accelerator
///    session: nothing is marked READY from it. A failing accelerator is left alone for [cooldown] (or until the setting of where models
///    run changes), then tried again.
///
/// **One session** ([WarmSession._compiling], CoreML and QNN, whose session is made for one size by itself and keeps its own cache): a
/// size the accelerator has not run yet is run on the processor while the accelerator makes it ready ([grace], [waitForPlan]).
///
/// A model that is not on such an accelerator ([openWarmSession] decides) runs on its one session, as before.
class WarmSession {
  final Future<WarmEngine> Function()? _openAccelerated;
  final Future<WarmEngine> Function() _openProcessor;
  final Duration grace;

  /// How long an accelerator that failed is left alone.
  final Duration cooldown;

  WarmSession.test(
      {required Future<WarmEngine> Function() accelerated, required Future<WarmEngine> Function() processor, this.grace = const Duration(seconds: 4), this.waitForPlan = false, this.cooldown = const Duration(minutes: 10)})
      : _openAccelerated = accelerated,
        _openProcessor = processor,
        slowLoad = const Duration(seconds: 60),
        maxOpen = 2;

  /// The per-size way, with the folder of the plans stood in for by [isReady], [markReady] and [reset] (tests).
  WarmSession.testSized(
      {required Future<WarmEngine> Function(String key) accelerated,
      required Future<WarmEngine> Function() processor,
      required Future<bool> Function(String key) isReady,
      required Future<bool> Function(String key) markReady,
      required Future<void> Function(String key) reset,
      Future<Set<String>> Function(String key)? planFiles,
      this.slowLoad = const Duration(seconds: 60),
      this.maxOpen = 2,
      this.cooldown = const Duration(minutes: 10)})
      : _openAccelerated = null,
        _openProcessor = processor,
        grace = Duration.zero,
        waitForPlan = false,
        _openSized = accelerated,
        _isReady = isReady,
        _markReady = markReady,
        _planFiles = planFiles,
        _reset = reset;

  WarmSession._sized(
      {required Future<WarmEngine> Function(String key) open,
      required Future<WarmEngine> Function() processor,
      required Future<bool> Function(String key) isReady,
      required Future<bool> Function(String key) markReady,
      required Future<void> Function(String key) reset,
      Future<Set<String>> Function(String key)? planFiles,
      String? model})
      : _openAccelerated = null,
        _openProcessor = processor,
        grace = Duration.zero,
        waitForPlan = false,
        cooldown = const Duration(minutes: 10),
        maxOpen = 2,
        _openSized = open,
        _isReady = isReady,
        _markReady = markReady,
        _planFiles = planFiles,
        _reset = reset,
        slowLoad = const Duration(seconds: 60),
        _model = model;

  WarmSession._plain(Future<WarmEngine> Function() open)
      : _openAccelerated = open,
        _openProcessor = open,
        grace = Duration.zero,
        waitForPlan = false,
        cooldown = const Duration(minutes: 10),
        maxOpen = 2,
        slowLoad = const Duration(seconds: 60),
        _plain = true;

  // (8 s: loading a plan of the handwriting reader from disk took 2.4 to 5 s on a Radeon 780M, and the first run of a session up to 7 s, a
  // run on the stale plan and the load of the right one; making a plan takes 6 to 8 minutes)
  WarmSession._compiling(this._openAccelerated, this._openProcessor, this._model, {this.waitForPlan = false})
      : grace = const Duration(seconds: 8),
        cooldown = const Duration(minutes: 10),
        slowLoad = const Duration(seconds: 60),
        maxOpen = 2;

  /// While a plan is made, wait for it instead of reading on the processor meanwhile (QNN on a phone: the processor's copy of the model
  /// beside the one being compiled took the app past what Android allows it, and it was killed). The processor is used only if the
  /// accelerator fails.
  final bool waitForPlan;

  /// The model's name as [onnxRuns] has it (null in tests).
  String? _model;

  // ---- per-size sessions (MIGraphX)

  /// How many accelerated sessions are open at most (each holds a plan in memory: 870 MB for the handwriting reader's network).
  final int maxOpen;
  Future<WarmEngine> Function(String key)? _openSized;
  Future<bool> Function(String key)? _isReady;
  Future<bool> Function(String key)? _markReady;
  Future<Set<String>> Function(String key)? _planFiles;

  /// Loading a READY plan from disk takes seconds (5 s for the 870 MB plan); a load that takes longer than this, or leaves a plan file
  /// the folder did not have, compiled a plan again (a new ROCm or ONNX Runtime names its plans differently): the size is not trusted then.
  final Duration slowLoad;
  Future<void> Function(String key)? _reset;

  /// The open accelerated sessions, the least recently used first.
  final Map<String, _SizedSession> _sessions = {};
  final Map<String, (DateTime, int)> _failedSizes = {};
  final Set<String> _knownReady = {};

  bool get _isSized => _openSized != null;

  bool _plain = false;
  Future<WarmEngine>? _accelerated, _processor;
  final Set<String> _ready = {};
  String? _compiling; // the size whose plan is being made
  (DateTime, int)? _failedAt; // (one session: when the accelerator failed, and under which setting)
  bool _closed = false;

  /// Whether the accelerator is left alone now (it failed lately, under the same setting of where models run).
  bool get _acceleratorFailed {
    final f = _failedAt;
    if (f == null) return false;
    if (f.$2 != onnxAccelerationChanges || DateTime.now().difference(f.$1) >= cooldown) {
      _failedAt = null;
      return false;
    }
    return true;
  }

  bool _sizeFailed(String k) {
    final f = _failedSizes[k];
    if (f == null) return false;
    if (f.$2 != onnxAccelerationChanges || DateTime.now().difference(f.$1) >= cooldown) {
      _failedSizes.remove(k);
      return false;
    }
    return true;
  }

  /// Sizes the accelerator has a plan for (for the settings, and tests).
  Set<String> get ready => _isSized ? {..._knownReady} : {..._ready};

  /// Whether [prepare] can make plans here (per-size sessions: MIGraphX).
  bool get canPrepare => _isSized;

  /// The size being planned for now, or null. While it is set the session must not be closed ([close] does not wait for the plan).
  String? get compiling => _compiling;

  /// The sizes whose accelerated session is open (the most recently used last).
  List<String> get open => [..._sessions.keys];

  /// Whether the last [run] was answered by the accelerator (per-size sessions); null before the first.
  bool? get lastOnAccelerator => _lastOnAccelerator;
  bool? _lastOnAccelerator;

  /// The size of the accelerator's last run (for a caller with several inputs: run this size first).
  String? get loaded => _loaded;
  String? _loaded;

  static String _folderKey(String key) => key.isEmpty ? 'one' : key;

  /// Runs the model. [inputs] makes the tensors (called once for each attempt, since a run that goes on in the background keeps its
  /// own); they are let go of here. [key] names the input size: runs with the same key share a plan. [accept] says whether an answer has
  /// the shape it must have; an accelerated answer that is refused is not used (the processor answers) and the plan of that size is
  /// thrown away (per-size sessions) or run again (one session, whose first run can be answered with another size's plan). The caller
  /// lets go of the outputs.
  Future<Map<String, OrtValue>> run(Future<Map<String, OrtValue>> Function() inputs, {String key = '', bool Function(Map<String, OrtValue> out)? accept, bool onProcessor = false}) async {
    if (onProcessor && !_plain) {
      _lastOnAccelerator = false;
      return _runOn(await (_processor ??= _openProcessor()), inputs, null);
    }
    if (_plain) return _runOn(await (_accelerated ??= _openAccelerated!()), inputs, accept);
    if (_isSized) return _runSized(_folderKey(key), inputs, accept);
    Future<Map<String, OrtValue>?>? pending; // the accelerator's run that goes on in the background
    // (while a plan is being made the accelerator is busy for minutes, and a run of a size it has a plan for would wait behind it)
    if (!_acceleratorFailed && _ready.contains(key) && _compiling == null) {
      final out = await _tryAccelerated(inputs, key, accept);
      if (out != null) return _checked(out, inputs, key);
    } else if (!_acceleratorFailed && _compiling == null) {
      _compiling = key;
      final attempt = _tryAccelerated(inputs, key, accept);
      final model = _model;
      if (waitForPlan && model != null) onnxNoteRun(model, onnxMakingPlan, running: true);
      final first = waitForPlan
          ? await attempt.whenComplete(() => model == null ? null : onnxNoteRun(model, onnxMakingPlan, running: false))
          : await Future.any<Map<String, OrtValue>?>([attempt, Future<Map<String, OrtValue>?>.delayed(grace)]);
      if (first != null) return _checked(first, inputs, key);
      if (!_acceleratorFailed && !waitForPlan) {
        debugPrint('onnx: no plan for size "$key" yet: reading on the processor while the accelerator makes one');
        pending = attempt;
        if (model != null) {
          onnxNoteRun(model, onnxMakingPlan, running: true);
          unawaited(attempt.whenComplete(() => onnxNoteRun(model, onnxMakingPlan, running: false)));
        }
      }
    }
    final Map<String, OrtValue> out;
    try {
      out = await _runOn(await (_processor ??= _openProcessor()), inputs, null);
    } catch (e) {
      // (a runtime pack's processor part may lack operators of this model: then the plan is waited for)
      final late = pending == null ? null : await pending;
      if (late != null) return late;
      rethrow;
    }
    // (the background run goes on; when it ends its answer is of no use to this reading)
    if (pending != null) {
      unawaited(pending.then((o) async {
        for (final v in o?.values ?? const <OrtValue>[]) {
          await v.dispose();
        }
      }));
    }
    return out;
  }

  // ---- per-size sessions

  int _loading = 0; // (background loads of plans going on)

  Future<bool> _readyOnDisk(String k) async {
    // (a plan in memory needs no folder; before a session is opened the folder is looked at again: it may be gone)
    if (_knownReady.contains(k) && _sessions.containsKey(k)) return true;
    if (await _isReady!(k)) {
      _knownReady.add(k);
      return true;
    }
    _knownReady.remove(k);
    return false;
  }

  Future<Map<String, OrtValue>> _runSized(String k, Future<Map<String, OrtValue>> Function() inputs, bool Function(Map<String, OrtValue>)? accept) async {
    if (!_closed && _compiling != k && !_sizeFailed(k) && await _readyOnDisk(k) && !_closed && _compiling != k) {
      final s = _sessions[k];
      if (s == null) {
        // (READY, but not in memory: load its plan in the background with this picture's own inputs, and read it on the processor meanwhile.
        // One load at a time: each passes through about 2.3 GB of temporary memory)
        if (_loading == 0) {
          _loading++;
          try {
            final before = await _planFiles?.call(k);
            final n = await _touch(k);
            if (n != null) {
              unawaited(_load(k, n, before, inputs, accept).whenComplete(() => _loading--));
            } else {
              _loading--;
            }
          } catch (_) {
            _loading--;
            rethrow;
          }
        }
      } else if (s.loaded) {
        _sessions.remove(k); // (the most recently used)
        _sessions[k] = s;
        final out = await _tryLive(k, s, inputs, accept);
        if (out != null) {
          _lastOnAccelerator = true;
          return _checked(out, inputs, k);
        }
      }
      // (else: the plan is being loaded just now: the processor reads)
    }
    _lastOnAccelerator = false;
    return _runOn(await (_processor ??= _openProcessor()), inputs, null);
  }

  /// Loads the plan of [key], when it is READY, now and waits for it (a timing wants the accelerator, not the processor meanwhile): true
  /// when the size's session is loaded and answers. False for a size that is not READY, being made, or whose accelerator failed lately.
  Future<bool> warm(String key, Future<Map<String, OrtValue>> Function() inputs, {bool Function(Map<String, OrtValue> out)? accept}) async {
    if (!_isSized || _closed) return false;
    final k = _folderKey(key);
    if (_compiling == k || _sizeFailed(k) || !await _readyOnDisk(k) || _closed || _compiling == k) return false;
    final have = _sessions[k];
    final before = have == null ? await _planFiles?.call(k) : null;
    final s = await _touch(k);
    if (s == null) return false;
    if (s.loaded) return true;
    try {
      final started = DateTime.now();
      final out = await _onAccelerator(k, s, inputs, accept);
      for (final v in out.values) {
        await v.dispose();
      }
      if (have == null && !await _trustLoad(k, s, before, started)) return false;
      return true;
    } catch (e) {
      await _failed(k, s, e);
      return false;
    }
  }

  /// The session of [k], opened and made the most recent; null when it cannot be (closed, or [maxOpen] sessions are all busy: the
  /// processor answers then). The least recently used session is closed, and its memory given back, BEFORE the new one is opened.
  Future<_SizedSession?> _touch(String k) async {
    final have = _sessions.remove(k);
    if (have != null) return _sessions[k] = have;
    while (_sessions.length >= maxOpen) {
      final victim = _sessions.entries.where((e) => e.value.busy == 0 && e.key != _compiling).firstOrNull;
      if (victim == null) return null;
      _sessions.remove(victim.key);
      debugPrint('onnx: the session of size "${victim.key}" is closed: ${_sessions.length + 1} are open');
      await victim.value.close();
      trimHeap();
    }
    if (_closed) return null;
    // (another call may have opened it, or filled the room, while the victim was closing)
    final again = _sessions.remove(k);
    if (again != null) return _sessions[k] = again;
    if (_sessions.length >= maxOpen) return null;
    return _sessions[k] = _SizedSession(() async => _openSized!(k));
  }

  /// A run on the accelerator's session of [k]: its answer, checked; throws when the session is not really on the accelerator or the
  /// answer is refused by [accept] (then the plan of the size is thrown away: the second one is an [_Refused]).
  Future<Map<String, OrtValue>> _onAccelerator(String k, _SizedSession s, Future<Map<String, OrtValue>> Function() inputs, bool Function(Map<String, OrtValue>)? accept) async {
    s.busy++;
    try {
      final engine = await s.engine;
      if (!engine.onAccelerator) throw StateError('the session of size "$k" is not on the accelerator (it fell back to the processor)');
      _loaded = null;
      final first = !s.loaded;
      final out = await _runOn(engine, inputs, null);
      if (first) trimHeap(); // (the first run loads the plan: see [trimHeap])
      if (accept != null && !accept(out)) {
        final shapes = [for (final v in out.values) v.shape];
        for (final v in out.values) {
          await v.dispose();
        }
        throw _Refused('the answer of size "$k" has the wrong shape $shapes');
      }
      s.loaded = true;
      _loaded = k;
      return out;
    } finally {
      s.busy--;
    }
  }

  /// A live run on a loaded session; null (the processor reads) when it fails.
  Future<Map<String, OrtValue>?> _tryLive(String k, _SizedSession s, Future<Map<String, OrtValue>> Function() inputs, bool Function(Map<String, OrtValue>)? accept) async {
    try {
      return await _onAccelerator(k, s, inputs, accept);
    } catch (e) {
      await _failed(k, s, e);
      return null;
    }
  }

  /// Loads the plan of a READY size in the background: the run is only for loading, its answer is let go of. [before]: the plan files the
  /// folder had before the session was opened.
  Future<void> _load(String k, _SizedSession s, Set<String>? before, Future<Map<String, OrtValue>> Function() inputs, bool Function(Map<String, OrtValue>)? accept) async {
    try {
      final started = DateTime.now();
      final out = await _onAccelerator(k, s, inputs, accept);
      for (final v in out.values) {
        await v.dispose();
      }
      await _trustLoad(k, s, before, started);
    } catch (e) {
      await _failed(k, s, e);
    }
  }

  /// Whether the load of a READY plan really only loaded it: a slow load, or a plan file with a name the folder did not have, means a
  /// plan was made (live, minutes, with the reader waiting). The size is not READY then: its session is closed and the folder emptied
  /// (the plan is made again by [prepare], never silently while reading).
  Future<bool> _trustLoad(String k, _SizedSession s, Set<String>? before, DateTime started) async {
    final slow = DateTime.now().difference(started) > slowLoad;
    final after = await _planFiles?.call(k);
    final fresh = before != null && after != null && after.difference(before).isNotEmpty;
    if (!slow && !fresh) {
      _knownReady.add(k);
      return true;
    }
    debugPrint('onnx: loading the plan of size "$k" ${slow ? 'took ${DateTime.now().difference(started).inSeconds} s' : 'made a new plan file'}: it was made again, the size is not READY');
    if (identical(_sessions[k], s)) _sessions.remove(k);
    _knownReady.remove(k);
    await s.close();
    await _reset!(k);
    return false;
  }

  /// A failed accelerated run: its session is closed; a wrong answer makes the size not READY (its folder is emptied, [prepare] makes it
  /// again), any other failure leaves the accelerator alone for [cooldown].
  Future<void> _failed(String k, _SizedSession s, Object e) async {
    if (identical(_sessions[k], s)) _sessions.remove(k);
    if (e is _Refused) {
      debugPrint('onnx: ${e.message}: the plan is thrown away, the processor reads this size');
      _knownReady.remove(k);
      await _reset!(k);
    } else {
      debugPrint('onnx: the accelerator could not run size "$k", the processor reads it for ${cooldown.inMinutes} minutes ($e)');
      _failedSizes[k] = (DateTime.now(), onnxAccelerationChanges);
    }
    if (_compiling != k) {
      await s.close();
      trimHeap();
    }
  }

  /// Makes the plan of [key] in its own folder, minutes the first time: opens its session, runs [inputs] on it, and when that really ran
  /// on the accelerator with an answer [accept] takes, marks the size READY. The session stays open for the readings that follow. A size
  /// that is READY already is only run once more to check it. Live readings of this size are on the processor meanwhile ([compiling]);
  /// those of other sizes go on. Throws when the accelerator cannot make the plan (the folder is emptied then); one plan at a time.
  Future<void> prepare(String key, Future<Map<String, OrtValue>> Function() inputs, {bool Function(Map<String, OrtValue> out)? accept}) async {
    if (!_isSized) throw StateError('This model has no plans to make.');
    if (_closed) throw StateError('The session is closed.');
    if (_compiling != null) throw StateError('A plan is being made already ($_compiling).');
    final k = _folderKey(key);
    final model = _model;
    _compiling = k;
    if (model != null) onnxNoteRun(model, onnxMakingPlan, running: true);
    try {
      final was = await _readyOnDisk(k);
      final old = _sessions.remove(k);
      if (!was) {
        // (a folder with plan files but no mark was left half way: emptied; a session opened on it would load them)
        await old?.close();
        await _reset!(k);
        _failedSizes.remove(k);
      } else if (old != null) {
        _sessions[k] = old;
      }
      final s = await _touch(k);
      if (s == null) throw StateError('No session of size "$key" can be opened now (all are in use, or the session is closed).');
      try {
        final out = await _onAccelerator(k, s, inputs, accept);
        for (final v in out.values) {
          await v.dispose();
        }
      } catch (e) {
        if (identical(_sessions[k], s)) _sessions.remove(k);
        await s.close();
        _knownReady.remove(k);
        if (!was || e is _Refused) await _reset!(k);
        throw StateError('The accelerator could not make the plan of size "$key": $e');
      }
      if (!was && !await _markReady!(k)) {
        // (no plan file in the folder: the run was not made on a plan, the size is not READY)
        if (identical(_sessions[k], s)) _sessions.remove(k);
        await s.close();
        await _reset!(k);
        throw StateError('The accelerator left no plan for size "$key".');
      }
      _knownReady.add(k);
    } finally {
      _compiling = null;
      if (model != null) onnxNoteRun(model, onnxMakingPlan, running: false);
    }
  }

  /// For finding out whether the accelerator answers what the processor does, on the app's own inputs: started with the environment
  /// variable NOTATION_CHECK_ACCELERATOR=1, every answer of the accelerator is worked out on the processor too, and how far apart they
  /// are is printed (a relative error of a few hundredths is what the graphics card files give; near 1 is a wrong answer).
  static final bool checkAgainstProcessor = !kIsWeb && Platform.environment['NOTATION_CHECK_ACCELERATOR'] == '1';

  Future<Map<String, OrtValue>> _checked(Map<String, OrtValue> out, Future<Map<String, OrtValue>> Function() inputs, String key) async {
    if (!checkAgainstProcessor) return out;
    try {
      final reference = await _runOn(await (_processor ??= _openProcessor()), inputs, null);
      for (final name in out.keys) {
        final a = await out[name]!.asFlattenedList(), b = await reference[name]?.asFlattenedList();
        if (b == null || a.length != b.length) {
          debugPrint('onnx check: size "$key", output $name: ${a.length} numbers on the accelerator, ${b?.length} on the processor');
          continue;
        }
        var diff = 0.0, norm = 0.0;
        for (var i = 0; i < a.length; i++) {
          final x = (a[i] as num).toDouble(), y = (b[i] as num).toDouble();
          diff += (x - y) * (x - y);
          norm += y * y;
        }
        debugPrint('onnx check: size "$key", output $name: relative error ${norm == 0 ? diff : math.sqrt(diff / norm)}');
      }
      for (final v in reference.values) {
        await v.dispose();
      }
    } catch (e) {
      debugPrint('onnx check: size "$key": the processor could not run it ($e)');
    }
    return out;
  }

  /// The run on the accelerator (one session); null (and no accelerator for [cooldown]) if it fails.
  Future<Map<String, OrtValue>?> _tryAccelerated(Future<Map<String, OrtValue>> Function() inputs, String key, bool Function(Map<String, OrtValue>)? accept) async {
    try {
      final engine = await (_accelerated ??= _openAccelerated!());
      final out = await _runOn(engine, inputs, accept, key: key);
      _ready.add(key);
      return out;
    } catch (e) {
      _failedAt = (DateTime.now(), onnxAccelerationChanges);
      debugPrint('onnx: the accelerator could not run the model, the processor reads for ${cooldown.inMinutes} minutes ($e)');
      return null;
    } finally {
      if (_compiling == key) _compiling = null;
    }
  }

  /// A run, and (when [accept] refuses the answer) a second one; an answer refused twice throws. With a [key] it is the accelerator's
  /// run (one session): which size is in memory is followed ([loaded]).
  Future<Map<String, OrtValue>> _runOn(WarmEngine engine, Future<Map<String, OrtValue>> Function() inputs, bool Function(Map<String, OrtValue>)? accept, {String? key}) async {
    for (var attempt = 0;; attempt++) {
      final given = await inputs();
      final Map<String, OrtValue> out;
      try {
        if (key != null) {
          _loaded = null; // (unknown until the run is done)
        }
        out = await engine.run(given);
      } finally {
        for (final v in given.values) {
          await v.dispose();
        }
      }
      if (accept == null || accept(out)) {
        if (key != null) _loaded = key;
        return out;
      }
      final shapes = [for (final v in out.values) v.shape];
      for (final v in out.values) {
        await v.dispose();
      }
      if (attempt >= 1) throw StateError('the answer has the wrong shape $shapes, twice');
      debugPrint('onnx: an answer of the wrong shape $shapes (a plan made for another size): running again');
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final accelerated = _accelerated, processor = _processor;
    final sessions = _sessions.entries.toList();
    _accelerated = _processor = null;
    _sessions.clear();
    // (a plan that is still being made holds the accelerator's thread: not waited for)
    for (final e in sessions) {
      if (e.key == _compiling) {
        unawaited(e.value.close());
      } else {
        await e.value.close();
      }
    }
    if (_compiling != null) {
      unawaited(accelerated?.then((e) => e.close()));
    } else {
      await (await accelerated)?.close();
    }
    await (await processor)?.close();
    trimHeap();
  }
}

/// An open accelerated session of one size ([WarmSession]).
class _SizedSession {
  final Future<WarmEngine> engine;
  bool loaded = false; // (its plan is in memory: a run has been answered)
  int busy = 0;
  _SizedSession(Future<WarmEngine> Function() open) : engine = open() {
    engine.then<void>((_) {}, onError: (_) {}); // (a failure is met where the session is used)
  }

  Future<void> close() async {
    try {
      await (await engine).close();
    } catch (_) {}
  }
}

/// An accelerated answer that [WarmSession.run]'s `accept` refused.
class _Refused implements Exception {
  final String message;
  _Refused(this.message);
  @override
  String toString() => message;
}

/// A model's free input size, which CoreML needs fixed: the dimension's [name] in the model, and where an input carries it ([input],
/// [axis]). The handwriting reader's vision network: ('4*m', pixel_values, 0), the number of patches.
typedef PinnedSize = ({String name, String input, int axis});

/// CoreML with a model whose input size is free (see [PinnedSize]): one session for the size of the inputs, opened with that size fixed
/// (CoreML builds it once per size and keeps it in a folder of its own, see [coreMlOptions]); another size closes it and opens that
/// size's. One at a time: each holds the whole model.
@visibleForTesting
class OneSizeAtATime {
  final PinnedSize pin;
  final Future<WarmEngine> Function(int size) open;
  WarmEngine? _engine;
  int? _size;
  OneSizeAtATime(this.pin, this.open);

  /// The size of the session that is open, or null.
  int? get size => _size;

  Future<Map<String, OrtValue>> run(Map<String, OrtValue> inputs) async {
    final given = inputs[pin.input];
    if (given == null) throw StateError('the model has no input ${pin.input}');
    final size = given.shape[pin.axis];
    if (_size != size) {
      final old = _engine;
      _engine = null;
      _size = null;
      await old?.close();
      _engine = await open(size);
      _size = size;
    }
    return _engine!.run(inputs);
  }

  Future<void> close() async {
    final e = _engine;
    _engine = null;
    _size = null;
    await e?.close();
  }

  WarmEngine get engine => WarmEngine(run, close);
}

/// Opens [path] for [WarmSession]: with an accelerator that compiles for exact sizes (see [onnxNeedsFixedShapes]) as two sessions (the
/// accelerated one on a thread of its own, and a processor one made when first needed); otherwise as the one [openOnnxSession] gives.
/// With CoreML and a model whose input size is free ([pin]) the accelerated one is a session per size (see [OneSizeAtATime]): a size it
/// has not built yet is read on the processor meanwhile.
///
/// With an accelerator that compiles for exact sizes (MIGraphX) every size is a session of its own with a plan folder of its own (see
/// [WarmSession] and [AcceleratorPlans]); A model of one size only (the formula encoder) has the key ''. The
/// processor's session is made when first needed. [processorPath]: another file of the same model for the processor (the handwriting
/// reader's 8-bit vision file is quicker there than the 16-bit one CoreML takes).
///
/// [parts]: the same model cut into parts (QNN on a phone: compiling the whole 868 MB vision network at once took the app past what
/// Android allows); used for the accelerated sessions of a pinned model, each part with the size fixed.
Future<WarmSession> openWarmSession(String path,
    {OrtSessionOptions? options, bool accelerate = true, PinnedSize? pin, String? processorPath, List<String>? parts}) async {
  // (parts without the whole file, as Android downloads the handwriting reader's 16-bit network: the processor runs the parts too)
  final onlyParts = parts != null && parts.isNotEmpty && !File(path).existsSync();
  Future<WarmEngine> processor() async => onlyParts
      ? WarmEngine.parts(parts, (p, _) => openOnnxSession(p, options: options, accelerate: false))
      : WarmEngine.of(await openOnnxSession(processorPath ?? path, options: options, accelerate: false));
  if (accelerate && pin != null && await onnxPinsSizes(path)) {
    OrtSessionOptions fixed(int size) => OrtSessionOptions(
          intraOpNumThreads: options?.intraOpNumThreads,
          interOpNumThreads: options?.interOpNumThreads,
          useArena: options?.useArena,
          sessionConfigs: options?.sessionConfigs,
          lowPriority: options?.lowPriority,
          ownThread: options?.ownThread,
          freeDimensions: {...?options?.freeDimensions, pin.name: size},
        );
    final sized = OneSizeAtATime(
        pin,
        (size) async => parts != null && parts.isNotEmpty
            ? WarmEngine.parts(parts, (p, accelerate) => accelerate ? openOnnxSession(p, options: fixed(size)) : openOnnxSession(p, options: options, accelerate: false))
            : WarmEngine.of(await openOnnxSession(path, options: fixed(size))));
    return WarmSession._compiling(
      () async => sized.engine,
      processor,
      onnxModelName(path),
      // (QNN: a phone has no room for the processor's copy beside the one being compiled; CoreML reads on the processor meanwhile)
      waitForPlan: !await onnxUsesCoreMl(),
    );
  }
  if (accelerate && await onnxNeedsFixedShapes()) {
    // (one folder for each size: the plugin's migraphx_model_cache_dir; every session loads or makes only the plan of its own size)
    OrtSessionOptions own(String dir) => OrtSessionOptions(
          intraOpNumThreads: options?.intraOpNumThreads,
          interOpNumThreads: options?.interOpNumThreads,
          useArena: options?.useArena,
          deviceId: options?.deviceId,
          sessionConfigs: options?.sessionConfigs,
          lowPriority: true,
          ownThread: true,
          providerOptions: {
            ...?options?.providerOptions,
            OrtProvider.MIGRAPHX: {...?options?.providerOptions?[OrtProvider.MIGRAPHX], migraphxCacheDirKey: dir},
          },
        );
    return WarmSession._sized(
      open: (key) async {
        final dir = await AcceleratorPlans.sizeFolder(path, key, create: true);
        if (dir == null) throw StateError('There is no folder for the plans of $path.');
        return WarmEngine.of(await openOnnxSession(path, options: own(dir.path), acceleratedOnly: true));
      },
      processor: processor, // (the file made for the processor, when there is one: the 8-bit one is quicker and smaller than the 16-bit file run on the processor)
      isReady: (key) => AcceleratorPlans.isReady(path, key),
      markReady: (key) => AcceleratorPlans.markReady(path, key),
      planFiles: (key) => AcceleratorPlans.planFiles(path, key),
      reset: (key) => AcceleratorPlans.reset(path, key),
      model: onnxModelName(path),
    );
  }
  if (onlyParts) return WarmSession._plain(processor);
  return WarmSession._plain(() async => WarmEngine.of(await openOnnxSession(path, options: options, accelerate: accelerate)));
}
