import 'dart:async';
import 'dart:io' show File, Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../llm/onnx_qwen.dart' show onnxThreads;
import '../llm/onnx_session.dart';
import '../llm/token_picker.dart';
import '../llm/warm_session.dart';
import 'glm_adapter.dart';
import 'glm_ocr.dart';
import 'glm_repick.dart';
import 'glm_word_bias.dart';
import 'paddle_vl.dart' show withoutLoop;

/// Reads pictures with GLM-OCR in ONNX Runtime (the two networks and the table of words made by
/// `tool/handwriting_bench/glm_onnx/make_release.py`) and returns the token ids written for each, as the app reads lines of
/// handwriting: the vision network turns the picture into one vector per 2 x 2 patches; the language model reads the prompt, with those
/// vectors in the places of the picture, and writes the text token by token (greedy). It is the same model the Python of the benchmark
/// ran, token for token.
///
/// Opening the two networks costs more than reading a block (2.1 s on a Ryzen 7 8845HS, about 760 MB of files), and the background
/// reading asks for block after block: they stay open for [keepOpen] after a reading and are let go of when nothing more is asked, or
/// at once when the system says memory is short. Both open hold about 870 MB (the language model alone about 410 MB).
class GlmOnnxReader with WidgetsBindingObserver {
  final Duration keepOpen;

  /// A reading comes every half minute or so while someone writes, and opening the networks took 10 to 20 s of a core on a Tab S6 Lite (and the
  /// memory of it made Android close other apps): they stay open two minutes, long enough to write on. (If the system is short of memory
  /// they are let go at once all the same, see [didHaveMemoryPressure]. In a browser, which has less to spare, 15 s.)
  GlmOnnxReader({Duration? keepOpen}) : keepOpen = keepOpen ?? (kIsWeb ? const Duration(seconds: 15) : const Duration(minutes: 2));

  /// Where the time went, in microseconds, by step (the vision network, the prompt, and for each token: the run of the language model, the
  /// making of its inputs, the choice of the token (see [TokenPicker]), the word's row of the table): for measuring. Cleared by the
  /// caller.
  final Map<String, int> spent = {};

  WarmSession? _vision;
  String? _visionFile;
  OrtSession? _language;
  TokenPicker? _picker;
  GlmEmbeddings? _table;

  int _openedAt = 0; // ([onnxAccelerationChanges] when the sessions were opened)

  /// The files the open sessions are of (another set closes them first).
  String? _files;
  Timer? _idle;
  bool _observing = false;
  Future<void> _turn = Future.value();

  /// The person's adapter the language model reads with ([useAdapter]); null: none, the model as published.
  GlmAdapter? _adapter;

  /// The question asked of the picture (see [GlmPromptKind]); the service sets it from the person's dictionaries.
  GlmPromptKind promptKind = GlmPromptKind.plain;

  /// The `lora.*` inputs made of [_adapter] (or of zeros) for the open language model, and which adapter they are of: made once and given
  /// at every step, let go of when the adapter or the session changes. Null when the graph has no such inputs (the published text.onnx).
  GlmLoraValues? _lora;
  Object? _loraOf;
  bool _graphHasLora = false;

  /// Low priority: the reading goes on in the background while the person writes, and takes only the time the screen leaves over.
  OrtSessionOptions _options() => OrtSessionOptions(intraOpNumThreads: onnxThreads, interOpNumThreads: 1, useArena: false, lowPriority: true);

  /// Reads with [adapter] from the next reading on (null: without one). Takes effect when the language model is next used; the values made
  /// of the one before are let go of then. A language model without the `lora.*` inputs ignores it ([takesAdapter] says).
  void useAdapter(GlmAdapter? adapter) {
    if (identical(adapter, _adapter)) return;
    _adapter = adapter;
  }

  /// Whether the open language model has the inputs of an adapter (false too while it is not open).
  bool get takesAdapter => _language != null && _graphHasLora;

  /// The `lora.*` inputs for [session] (null if its graph has none), made again only when the adapter or the session is another.
  Future<Map<String, OrtValue>?> _loraInputs(OrtSession session) async {
    _graphHasLora = session.inputNames.contains(GlmLoraMatrix.probe);
    if (!_graphHasLora) return null;
    final want = _adapter ?? #zeros;
    if (_lora == null || _loraOf != want) {
      final old = _lora;
      _lora = null;
      await old?.dispose();
      _lora = _adapter == null ? await GlmLoraValues.zeros() : await _adapter!.toOrtValues();
      _loraOf = want;
    }
    return _lora!.inputs;
  }

  /// The token ids of each of [pictures]. One call at a time: the sessions are shared.
  Future<List<List<int>>> read(String visionPath, String textPath, String embeddingsPath, List<GlmPicture> pictures, {int maxTokens = 80}) async =>
      [for (final r in await readScored(visionPath, textPath, embeddingsPath, pictures, maxTokens: maxTokens)) r.tokens];

  /// [read], with how sure the model was of each reading: the geometric mean of the probabilities of the tokens it chose (1 when it wrote
  /// nothing), and the probability of each token. A drawing read as text is read with little confidence; a word it was unsure of has a
  /// token with a low one.
  ///
  /// With [bias], the tokens are steered to the person's words (see [GlmWordBias]); the confidence stays the model's own. With [repick], unsure
  /// words that are no dictionary words are put right while the text is written (see [GlmRepick]).
  Future<List<GlmReading>> readScored(String visionPath, String textPath, String embeddingsPath, List<GlmPicture> pictures, {int maxTokens = 80, GlmWordBias? bias, GlmRepick? repick}) {
    final result = _turn.then((_) => _read(visionPath, textPath, embeddingsPath, pictures, maxTokens, bias, repick));
    _turn = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<List<GlmReading>> _read(String visionPath, String textPath, String embeddingsPath, List<GlmPicture> pictures, int maxTokens, GlmWordBias? bias, GlmRepick? repick) async {
    _idle?.cancel();
    final files = '$visionPath\u0000$textPath\u0000$embeddingsPath';
    // (other files, or the setting of where models run changed since they were opened: opened again. The vision network may be open
    // without the others, for making plans: see [withVision])
    if ((_files != null && _files != files) || _openedAt != onnxAccelerationChanges) await _close();
    if (_vision != null && _visionFile != visionPath) await _closeVision();
    _files = files;
    _openedAt = onnxAccelerationChanges;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    try {
      // (a quantised network cannot run on an accelerator that compiles for exact sizes: it is cut into pieces, each compiled, and the
      // quantised ones run on the processor anyway, so it would only make the first reading take for ever; CoreML cannot build the 8-bit
      // one as an MLProgram, and its older format ran it 3 to 10 times slower than the processor on a Mac)
      // (on CoreML the 16-bit file runs one picture width at a time, the number of patches fixed; while a width is first built, the
      // processor reads, with the 8-bit file if it is still there: quicker on the processor than the 16-bit one)
      final vision = await _openVision(visionPath);
      final seeing = Stopwatch()..start();
      final List<Float32List> features;
      try {
        features = await _seeAll(vision, pictures);
      } catch (_) {
        // (an error of the vision network: the accelerated sessions of the vision have dealt with theirs themselves, see [WarmSession]; what
        // reaches here is the processor's, or the inputs: this network is opened again. Not while it makes a plan)
        if (vision.compiling == null) await _closeVision();
        rethrow;
      }
      spent['vision'] = (spent['vision'] ?? 0) + seeing.elapsedMicroseconds;
      final table = _table ??= await GlmEmbeddings.open(embeddingsPath);
      final language = _language ??= await openOnnxSession(textPath, options: _options(), accelerate: false);
      final picker = _picker ??= await TokenPicker.open();
      final lora = await _loraInputs(language);
      return [
        for (var i = 0; i < pictures.length; i++)
          await _write(language, picker, pictures[i], features[i], table, maxTokens, spent, bias, repick, promptKind, lora).then((r) {
            final tokens = withoutLoop(r.tokens);
            return (tokens: tokens, confidence: r.confidence, logProbs: r.logProbs.sublist(0, tokens.length));
          }),
      ];
    } catch (_) {
      // (the language model, the word table and the token picker may be in a bad state after an error: opened again. The vision network is
      // not let go of for them: its plans and sessions took minutes to make, and it is not what failed)
      await _closeText();
      rethrow;
    } finally {
      if (_files != null) {
        if (keepOpen == Duration.zero) {
          await _close();
        } else {
          _idle = Timer(keepOpen, _idleClose);
        }
      }
    }
  }

  /// The quiet time is over: let go, unless the accelerator is still making a plan (letting go would throw the minutes of work away, and the
  /// next reading would begin the same plan again).
  void _idleClose() {
    if (compiling != null) {
      _idle = Timer(keepOpen, _idleClose);
    } else {
      debugPrint('onnx: glm let go: quiet for ${keepOpen.inSeconds} s');
      unawaited(close());
    }
  }

  /// How many accelerated sessions (one plan in memory each) the vision network has open.
  int get acceleratedSessions => _vision?.open.length ?? 0;

  /// The size whose plan the vision network is making now, or null. The networks are not let go of meanwhile (see [didHaveMemoryPressure]).
  String? get compiling => _vision?.compiling;

  /// Opens (or takes) the vision network at [visionPath], the way a reading does.
  Future<WarmSession> _openVision(String visionPath) async {
    final have = _vision;
    if (have != null) return have;
    final made = await openWarmSession(visionPath,
        options: _options(),
        accelerate: onnxCheckedForFp16(visionPath) || !await onnxTakesOnlyFp16Files(),
        pin: glmVisionPin,
        processorPath: _quickerOnProcessor(visionPath),
        parts: _parts(visionPath));
    _visionFile = visionPath;
    return _vision = made;
  }

  /// What the vision network makes of each of [pictures]: one row of [glmHidden] numbers for every 2 x 2 patches (the vectors that stand
  /// in the places of the picture in the prompt), as the reading uses them. For training, which needs them again and again for the same
  /// picture and so keeps them. Waits for the reading going on; the networks are let go of after [keepOpen] like after a reading.
  Future<List<Float32List>> see(String visionPath, List<GlmPicture> pictures) {
    final result = _turn.then((_) => withVision(visionPath, (vision) => _seeAll(vision, pictures)));
    _turn = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Runs [body] with the vision network at [visionPath] (the very session the readings use: making a plan for a size is done in it, while
  /// the readings go on, on the processor for that size). It does not wait for the reading going on, and holds the networks open while it
  /// runs; afterwards they are let go of after [keepOpen] like after a reading.
  Future<T> withVision<T>(String visionPath, Future<T> Function(WarmSession vision) body) async {
    _idle?.cancel();
    _openedAt = onnxAccelerationChanges;
    if (_vision != null && _visionFile != visionPath) await _closeVision();
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    try {
      return await body(await _openVision(visionPath));
    } finally {
      if (compiling == null && (_vision != null || _files != null)) {
        if (keepOpen == Duration.zero) {
          unawaited(close());
        } else {
          _idle?.cancel();
          _idle = Timer(keepOpen, _idleClose);
        }
      }
    }
  }

  Future<void> _closeVision() async {
    final vision = _vision;
    if (vision != null && vision.compiling != null) {
      // (a plan is being made in it: another session on the same folder would make the same plan again, and closing throws the minutes
      // away. It is closed by the idle timer once the plan is done, see [_idleClose]; until then the readings use it as it is)
      debugPrint('onnx: the vision network is kept: a plan is being made');
      _idle ??= Timer(keepOpen == Duration.zero ? const Duration(seconds: 5) : keepOpen, _idleClose);
      return;
    }
    _vision = null;
    _visionFile = null;
    await vision?.close();
  }

  /// Lets go of the language model, the word table and the token picker.
  Future<void> _closeText() async {
    final language = _language, table = _table, picker = _picker;
    _language = null;
    _picker = null;
    _table = null;
    final lora = _lora;
    _lora = null;
    _loraOf = null;
    _graphHasLora = false;
    await lora?.dispose();
    await language?.close();
    await table?.close();
    await picker?.close();
  }

  /// Whether any of the networks is open.
  bool get isOpen => _vision != null || _language != null || _table != null;

  /// Lets go of the networks (after the reading going on now, if one is).
  Future<void> close() {
    final done = _turn.then((_) => _close());
    _turn = done;
    return done;
  }

  Future<void> _close() async {
    _idle?.cancel();
    _idle = null;
    _files = null;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    await _closeVision();
    await _closeText();
  }

  @override
  void didHaveMemoryPressure() {
    if (compiling != null) {
      debugPrint('onnx: glm kept: the system is short of memory, but a plan is being made (minutes of work)');
      return;
    }
    debugPrint('onnx: glm let go: the system is short of memory');
    unawaited(close());
  }
}

/// The size of a picture as the accelerator sees it (it makes one plan for each).
String _sizeOf(GlmPicture p) => '${p.gridHeight}x${p.gridWidth}';

/// [_see] of every picture, in an order that changes the accelerator's plan as seldom as possible: the size whose plan is in memory first,
/// then the others size by size (MIGraphX holds one plan; changing it loads the other from disk, about 3 s, where a run takes 0.3 s).
Future<List<Float32List>> _seeAll(WarmSession vision, List<GlmPicture> pictures) async {
  final loaded = vision.loaded;
  final order = List.generate(pictures.length, (i) => i)
    ..sort((a, b) {
      final ka = _sizeOf(pictures[a]), kb = _sizeOf(pictures[b]);
      if ((ka == loaded) != (kb == loaded)) return ka == loaded ? -1 : 1;
      final byCount = pictures[a].count.compareTo(pictures[b].count);
      return byCount != 0 ? byCount : ka.compareTo(kb);
    });
  final features = List<Float32List?>.filled(pictures.length, null);
  for (final i in order) {
    features[i] = await _see(vision, pictures[i]);
  }
  return [for (final f in features) f!];
}

/// Whether the vision network's answer for [count] patches has the shape it must: one row of [glmHidden] numbers for every 2 x 2 patches
/// ([count] ~/ 4 rows, [wanted] numbers). An answer of another picture size (a plan of another size) fails it.
bool _rightShape(List<int> shape, int count, int wanted) => glmVisionShapeOk(shape, count, wanted);

/// Whether the vision network's answer [shape] for [count] patches is the one it must be ([wanted] numbers).
bool glmVisionShapeOk(List<int> shape, int count, int wanted) {
  if (shape.length == 2) return shape[0] == count ~/ 4 && shape[1] == glmHidden;
  return shape.isNotEmpty && shape.last == glmHidden && shape.fold<int>(1, (a, b) => a * b) == wanted;
}

Future<Float32List> _see(WarmSession vision, GlmPicture p) async {
  // (every 2 x 2 patches make one row of features)
  final wanted = (p.count ~/ 4) * glmHidden;
  // (an answer of another size is the plan of another picture size, which the accelerator can give on the first run of a session: see
  // [WarmSession.run]; it runs again then)
  final out = await vision.run(
    () async => {
      'pixel_values': await OrtValue.fromList(p.patches, [p.count, 3 * 2 * glmPatch * glmPatch]),
      'pos_ids': await int64Value(glmPatchPositions(p.gridHeight, p.gridWidth), [p.count, 2]),
    },
    key: _sizeOf(p),
    accept: (out) => _rightShape(out.values.first.shape, p.count, wanted),
  );
  try {
    final flat = await out.values.first.asFlattenedList();
    if (flat.length != wanted) throw StateError('The vision network gave ${flat.length} numbers where $wanted were expected.');
    if (flat is Float32List) return flat; // (the plugin hands float tensors over as they are: nothing to copy)
    final features = Float32List(flat.length);
    for (var i = 0; i < flat.length; i++) {
      features[i] = (flat[i] as num).toDouble();
    }
    return features;
  } finally {
    for (final v in out.values) {
      await v.dispose();
    }
  }
}

/// The language model after some tokens: what its last step made (the scores, the cache), and what the next one needs to know. The cache
/// values are immutable outputs of the step that made them, so keeping a state is only not letting go of its values yet (see [GlmDecodeHost]).
class _OrtState {
  /// The scores of the last position (null for the empty state before the prompt).
  final OrtValue? logits;

  /// The cache as the next step takes it (`past_key_values.*`), and the same values as a list to let go of.
  final Map<String, OrtValue> cache;
  final List<OrtValue> held;

  /// How long the attention mask is (its first place is 0, the rest 1), and the position of the next token.
  final int maskLength, next;
  const _OrtState(this.logits, this.cache, this.held, this.maskLength, this.next);
}

/// The language model's turn: the cache stays on the native side; its first position is one of zeros that the mask hides (the graph
/// wants a cache with something in it), and the model is given the position of every token itself (the picture's tokens have
/// three: time, row and column). The token loop is [glmDecode]; this is the model it runs on.
Future<GlmReading> _write(OrtSession session, TokenPicker picker, GlmPicture picture, Float32List features, GlmEmbeddings table, int maxTokens, Map<String, int> spent, GlmWordBias? bias, GlmRepick? repick, GlmPromptKind kind, [Map<String, OrtValue>? lora]) async {
  Future<T> timed<T>(String what, Future<T> Function() f) async {
    final watch = Stopwatch()..start();
    try {
      return await f();
    } finally {
      spent[what] = (spent[what] ?? 0) + watch.elapsedMicroseconds;
    }
  }

  final prompt = glmPrompt(picture.gridHeight, picture.gridWidth, kind);
  final positions = glmPromptPositions(picture.gridHeight, picture.gridWidth, kind);
  final empty = await OrtValue.fromList(Float32List(glmKvHeads * glmHeadDim), [1, glmKvHeads, 1, glmHeadDim]);
  final letGo = <Future<void>>[];

  Future<void> release(_OrtState s) async {
    for (final v in s.held) {
      letGo.add(v.dispose());
    }
    final scores = s.logits;
    if (scores != null) letGo.add(scores.dispose());
  }

  // [count] tokens ([embeddings], at [where]) from [from]: the state after them. Without [keep] [from] is let go of (what its step made),
  // also when the step fails.
  Future<_OrtState> step(_OrtState from, Float32List embeddings, List<int> where, int count, {bool keep = false, String run = 'step.run'}) async {
    try {
      // (made together: each is a call to the plugin, and they need not wait for one another)
      final mask = List<int>.generate(from.maskLength, (i) => i == 0 ? 0 : 1);
      final made = await timed('step.inputs', () => Future.wait([OrtValue.fromList(embeddings, [1, count, glmHidden]), int64Value(where, [3, 1, count]), int64Value(mask, [1, mask.length])]));
      final input = made[0], position = made[1], attention = made[2];
      final Map<String, OrtValue> out;
      try {
        out = await timed(run, () => session.run({'inputs_embeds': input, 'position_ids': position, 'attention_mask': attention, ...from.cache, ...?lora}));
      } finally {
        for (final v in [input, position, attention]) {
          letGo.add(v.dispose());
        }
      }
      if (!keep) await release(from);
      final logits = out.remove('logits')!;
      return _OrtState(logits, {for (final e in out.entries) e.key.replaceFirst('present.', 'past_key_values.'): e.value}, out.values.toList(), from.maskLength + count, from.next + (count == 1 ? 1 : 0));
    } catch (_) {
      if (!keep) await release(from);
      rethrow;
    }
  }

  var steer = bias?.start();
  final host = _OrtDecode(
    pickWith: (s, soFar) async {
      // (picked where the scores are: two numbers come over, see [TokenPicker])
      // (steered only inside a word that begins like one of the person's: else the plain picker, as before)
      final along = steer?.next();
      return timed('step.pick', () => along == null ? picker.pick(s.logits!) : picker.pickGlmBiased(s.logits!, along.ids, along.values, along.endBoost));
    },
    logProbWith: (s, token) => timed('repick.logprob', () => picker.logProbOf(s.logits!, token)),
    feedWith: (from, token, keep) async => step(from, await timed('step.embed', () => table.row(token)), [from.next, from.next, from.next], 1, keep: keep),
    releaseWith: release,
    onAccepted: (token) {
      steer?.add(token);
      spent['tokens'] = (spent['tokens'] ?? 0) + 1;
    },
    onReplaced: (all) {
      // (the steering follows the tokens that are written now)
      if (bias == null) return;
      steer = bias.start();
      for (final t in all) {
        steer!.add(t);
      }
    },
  );
  late final List<int> tokens;
  late final List<double> logProbs;
  try {
    final first = Float32List(prompt.length * glmHidden);
    for (var i = 0; i < prompt.length; i++) {
      final row = prompt[i] == glmImageToken ? features.sublist((i - glmPromptBefore.length) * glmHidden, (i - glmPromptBefore.length + 1) * glmHidden) : await table.row(prompt[i]);
      first.setRange(i * glmHidden, (i + 1) * glmHidden, row);
    }
    final next = positions.reduce((a, b) => a > b ? a : b) + 1;
    final cache = <String, OrtValue>{
      for (var i = 0; i < glmLayers; i++) ...{'past_key_values.$i.key': empty, 'past_key_values.$i.value': empty},
    };
    final start = await step(_OrtState(null, cache, const [], 1, next), first, positions, prompt.length, run: 'prompt.run');
    final done = await glmDecode(host, start, maxTokens, repick);
    tokens = done.tokens;
    logProbs = done.logProbs;
    if (done.repicked.isNotEmpty) spent['repicked'] = (spent['repicked'] ?? 0) + done.repicked.length;
  } finally {
    letGo.add(empty.dispose());
    await Future.wait(letGo);
  }
  final total = logProbs.fold(0.0, (a, b) => a + b);
  return (tokens: tokens, confidence: tokens.isEmpty ? 1.0 : math.exp(total / tokens.length), logProbs: logProbs);
}

/// [_write]'s model for [glmDecode], made of the closures that know the session.
class _OrtDecode implements GlmDecodeHost<_OrtState> {
  final Future<({int token, double logProb})> Function(_OrtState state, List<int> soFar) pickWith;
  final Future<double> Function(_OrtState state, int token) logProbWith;
  final Future<_OrtState> Function(_OrtState from, int token, bool keep) feedWith;
  final Future<void> Function(_OrtState state) releaseWith;
  final void Function(int token) onAccepted;
  final void Function(List<int> all) onReplaced;

  _OrtDecode({required this.pickWith, required this.logProbWith, required this.feedWith, required this.releaseWith, required this.onAccepted, required this.onReplaced});

  @override
  Future<({int token, double logProb})> pick(_OrtState state, List<int> soFar) => pickWith(state, soFar);

  @override
  Future<double> logProbOf(_OrtState state, int token) => logProbWith(state, token);

  @override
  Future<_OrtState> feed(_OrtState from, int token, {required bool keepFrom}) => feedWith(from, token, keepFrom);

  @override
  Future<void> release(_OrtState state) => releaseWith(state);

  @override
  void accepted(int token) => onAccepted(token);

  @override
  void replaced(List<int> tokens) => onReplaced(tokens);
}

/// What was read of one picture: its tokens, how sure the model was of them all together (see [GlmOnnxReader.readScored]), and the
/// log probability the model gave each token it chose (as many as the tokens).
typedef GlmReading = ({List<int> tokens, double confidence, List<double> logProbs});

/// The vision network's free input size: the number of patches (pixel_values is [patches, 1176]). CoreML can only build the network
/// with it fixed (it fails on the free one, error -14), so it runs one picture width at a time (see [PinnedSize]).
const PinnedSize glmVisionPin = (name: '4*m', input: 'pixel_values', axis: 0);

/// The 16-bit vision network cut into parts (tool/split_glm_vision.py: vision-gpu.part1.onnx, part2, ...), when they are next to it: on
/// Android, where QNN compiles and runs each on its own, one at a time (the whole at once took the app past 3.3 GB on a phone with 6 GB,
/// and Android killed it).
List<String>? _parts(String visionPath) {
  if (kIsWeb || !Platform.isAndroid || !visionPath.endsWith('/vision-gpu.onnx')) return null;
  final stem = visionPath.substring(0, visionPath.length - '.onnx'.length);
  final parts = [for (var i = 1; File('$stem.part$i.onnx').existsSync(); i++) '$stem.part$i.onnx'];
  return parts.length >= 2 ? parts : null;
}

/// The 8-bit vision file next to the 16-bit one, if it is there: the processor reads quicker with it (the answers have the same shape).
String? _quickerOnProcessor(String visionPath) {
  if (kIsWeb || !visionPath.endsWith('/vision-gpu.onnx')) return null;
  final standard = '${visionPath.substring(0, visionPath.length - 'vision-gpu.onnx'.length)}vision.onnx';
  return File(standard).existsSync() ? standard : null;
}
