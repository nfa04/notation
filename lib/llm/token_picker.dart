import 'dart:async';
import 'dart:io' show File, pid;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'onnx_session.dart' show int64Value;

/// The next token of a language model's scores, picked inside ONNX Runtime (assets/onnx/pick_token.onnx, made by tool/make_pick_token.py):
/// two numbers come over to Dart instead of every score (59,392 for GLM-OCR). That copy and the loops over it took about 7.5 ms a token on
/// a Ryzen 7 8845HS, on the screen's thread. (A few nodes on the processor: never worth an accelerator.)
class TokenPicker {
  final OrtSession _session;
  TokenPicker._(this._session);

  static Future<TokenPicker> open() async => TokenPicker._(await _openAsset(_asset));

  static Future<OrtSession> _openAsset(String asset) async {
    final options = OrtSessionOptions(intraOpNumThreads: 1, interOpNumThreads: 1);
    if (kIsWeb) return OnnxRuntime().createSessionFromAsset(asset, options: options);
    // (not createSessionFromAsset: it keeps the copy of an asset by its name only, so a changed model would never reach a device that
    // had the old one. The copy here is named by what is in it)
    final bytes = (await rootBundle.load(asset)).buffer.asUint8List();
    var hash = 0x811c9dc5;
    for (final b in bytes) {
      hash = ((hash ^ b) * 0x01000193) & 0xffffffff;
    }
    final file = File(p.join((await getTemporaryDirectory()).path, '${p.basenameWithoutExtension(asset)}-${hash.toRadixString(16)}.onnx'));
    if (!file.existsSync() || file.lengthSync() != bytes.length) {
      final part = File('${file.path}.$pid.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    }
    return OnnxRuntime().createSession(file.path, options: options);
  }

  static const _asset = 'assets/onnx/pick_token.onnx';

  /// GLM-OCR's picker steered by the person's words (assets/onnx/pick_token_glm_bias.onnx, see lib/ink/glm_word_bias.dart): opened the
  /// first time it is asked for.
  OrtSession? _glmBias;

  /// The best token of the last position of [logits] ([1, T, vocabulary]; the first of equal ones) and its log probability. [logits] is
  /// not let go of.
  Future<({int token, double logProb})> pick(OrtValue logits) async {
    final out = await _session.run({'logits': logits});
    // (one output, read with one call; let go of without waiting: every call to the plugin costs, 2 to 3 ms on Linux)
    try {
      final both = await out['picked']!.asFlattenedList();
      return (token: (both[0] as num).round(), logProb: (both[1] as num).toDouble());
    } finally {
      for (final v in out.values) {
        unawaited(v.dispose());
      }
    }
  }

  /// [pick] for GLM-OCR, with [ids] given [values] more score and every token that ends a word [endBoost] more (see
  /// `tool/make_pick_token.py`). The log probability is the model's own, without the bias.
  Future<({int token, double logProb})> pickGlmBiased(OrtValue logits, List<int> ids, List<double> values, double endBoost) async {
    final session = _glmBias ??= await _openAsset('assets/onnx/pick_token_glm_bias.onnx');
    // (the graph wants at least one id: an id with nothing added changes nothing)
    if (ids.isEmpty) {
      ids = const [0];
      values = const [0.0];
    }
    final inputs = await Future.wait([
      int64Value(ids, [ids.length]),
      OrtValue.fromList(Float32List.fromList(values), [values.length]),
      OrtValue.fromList(Float32List.fromList([endBoost]), [1]),
    ]);
    try {
      final out = await session.run({'logits': logits, 'bias_ids': inputs[0], 'bias_values': inputs[1], 'end_boost': inputs[2]});
      try {
        final both = await out['picked']!.asFlattenedList();
        return (token: (both[0] as num).round(), logProb: (both[1] as num).toDouble());
      } finally {
        for (final v in out.values) {
          unawaited(v.dispose());
        }
      }
    } finally {
      for (final v in inputs) {
        unawaited(v.dispose());
      }
    }
  }

  OrtSession? _logProb;

  /// The log probability that the last position of [logits] gives [token] (assets/onnx/log_prob_of.onnx, made by tool/make_pick_token.py).
  /// For scoring words that were not the best choice (see lib/ink/glm_repick.dart): three calls to the plugin, about 6 to 9 ms on Linux,
  /// where bringing the 59,392 scores over would take about 7.5 ms and a loop over them on top. [logits] is not let go of.
  Future<double> logProbOf(OrtValue logits, int token) async {
    final session = _logProb ??= await _openAsset('assets/onnx/log_prob_of.onnx');
    final id = await int64Value([token], [1]);
    try {
      final out = await session.run({'logits': logits, 'ids': id});
      try {
        final one = await out['log_probs']!.asFlattenedList();
        return (one[0] as num).toDouble();
      } finally {
        for (final v in out.values) {
          unawaited(v.dispose());
        }
      }
    } finally {
      unawaited(id.dispose());
    }
  }

  Future<void> close() async {
    await _session.close();
    await _glmBias?.close();
    await _logProb?.close();
    _glmBias = null;
    _logProb = null;
  }
}

