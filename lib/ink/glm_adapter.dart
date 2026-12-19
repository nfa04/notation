import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:path/path.dart' as p;

import 'glm_ocr.dart';

/// The person's own adapter for GLM-OCR: a small LoRA (low-rank change) on the attention and feed-forward weights of the language model's 16
/// layers, trained on the lines the person corrected, which makes the reader write what they write (their words, their hand) where the
/// published model would write something similar. The rank is [glmLoraRank]; the scale is folded into the B matrices, so the network only
/// adds `x * A * B` to what each weight gives. All zeros (and a B of zeros is enough) reads exactly as the model without an adapter.
///
/// One flat list of [glmLoraCount] numbers holds it, in the order the training graph and `adapter.bin` have: for every layer 0 to 15, for
/// every module of [glmLoraModules], the matrix A ([in] x 16, row by row), then B (16 x [out]). The reader's graph takes the same numbers
/// as 192 inputs of their own (`lora.{layer}.{module}.a` and `.b`): one flat input would have to be cut into pieces at every token, 30 MB
/// of copying each.
const glmLoraRank = 16;

/// The modules of a layer that carry a LoRA, in the order of the flat list, with the size of the weight each changes.
const glmLoraModules = <({String name, int input, int output})>[
  (name: 'q', input: 1536, output: 2048),
  (name: 'k', input: 1536, output: 1024),
  (name: 'v', input: 1536, output: 1024),
  (name: 'o', input: 2048, output: 1536),
  (name: 'gate_up', input: 1536, output: 9216),
  (name: 'down', input: 4608, output: 1536),
];

/// How many numbers one layer takes: 16 x (in + out) of every module.
final int _perLayer = glmLoraModules.fold(0, (sum, m) => sum + glmLoraRank * (m.input + m.output));

/// How many numbers the adapter has (7,471,104).
final int glmLoraCount = _perLayer * glmLayers;

/// One of the 192 matrices of the adapter: where it is in the flat list, and its shape.
class GlmLoraMatrix {
  /// `lora.{layer}.{module}.a` or `.b`: the name of the input of the reader's graph.
  final String name;
  final int layer;
  final String module;
  final bool isA;
  final int offset, rows, columns;
  const GlmLoraMatrix(this.name, this.layer, this.module, this.isA, this.offset, this.rows, this.columns);

  int get length => rows * columns;
  List<int> get shape => [rows, columns];

  /// The name of the input a graph with adapter support has for the first matrix (its presence is what says the graph has them all).
  static const probe = 'lora.0.q.a';
}

/// The 192 matrices in the order of the flat list.
final List<GlmLoraMatrix> glmLoraMatrices = () {
  final out = <GlmLoraMatrix>[];
  var at = 0;
  for (var layer = 0; layer < glmLayers; layer++) {
    for (final m in glmLoraModules) {
      out.add(GlmLoraMatrix('lora.$layer.${m.name}.a', layer, m.name, true, at, m.input, glmLoraRank));
      at += m.input * glmLoraRank;
      out.add(GlmLoraMatrix('lora.$layer.${m.name}.b', layer, m.name, false, at, glmLoraRank, m.output));
      at += glmLoraRank * m.output;
    }
  }
  return out;
}();

/// What the first bytes of `adapter.bin` are.
const _magic = 'GLMLORA1';
const _headerBytes = 8 + 4 * 4;

/// The file's name, next to the model's files.
const glmAdapterFile = 'adapter.bin';

class GlmAdapter {
  /// The [glmLoraCount] numbers.
  final Float32List values;

  /// How many training steps went into it (0: not trained here, or zeros).
  final int steps;

  GlmAdapter(this.values, {this.steps = 0}) {
    if (values.length != glmLoraCount) throw ArgumentError('An adapter has $glmLoraCount numbers, not ${values.length}.');
  }

  /// An adapter that changes nothing.
  factory GlmAdapter.zeros() => GlmAdapter(Float32List(glmLoraCount));

  /// The start of a training: every A drawn evenly from -1/sqrt(in) to 1/sqrt(in) (what PyTorch's LoRA starts with), every B zero, so it
  /// reads as the model does until the first step moves it (a zero A as well would never move: its gradient is zero too).
  factory GlmAdapter.initial({int seed = 1}) {
    final rng = math.Random(seed);
    final v = Float32List(glmLoraCount);
    for (final m in glmLoraMatrices) {
      if (!m.isA) continue;
      final bound = 1 / math.sqrt(m.rows);
      for (var i = 0; i < m.length; i++) {
        v[m.offset + i] = (rng.nextDouble() * 2 - 1) * bound;
      }
    }
    return GlmAdapter(v);
  }

  /// The numbers of [matrix] as a view of the flat list (nothing is copied).
  Float32List view(GlmLoraMatrix matrix) => Float32List.sublistView(values, matrix.offset, matrix.offset + matrix.length);

  /// The file's bytes. Throws nothing; [fromBytes] is the way back.
  Uint8List toBytes() {
    final out = Uint8List(_headerBytes + values.length * 4);
    final data = ByteData.sublistView(out);
    out.setRange(0, 8, _magic.codeUnits);
    data.setUint32(8, 1, Endian.little);
    data.setUint32(12, glmLoraRank, Endian.little);
    data.setUint32(16, values.length, Endian.little);
    data.setUint32(20, steps, Endian.little);
    // (little endian numbers: the bytes of a float list on every platform we run on)
    out.setRange(_headerBytes, out.length, Uint8List.sublistView(values));
    return out;
  }

  /// The adapter of [bytes]; null when they are not one (wrong magic, version, rank or count, or cut short: a half-written file is not used).
  static GlmAdapter? fromBytes(Uint8List bytes) {
    if (bytes.length != _headerBytes + glmLoraCount * 4) return null;
    if (String.fromCharCodes(bytes, 0, 8) != _magic) return null;
    final data = ByteData.sublistView(bytes);
    if (data.getUint32(8, Endian.little) != 1 || data.getUint32(12, Endian.little) != glmLoraRank || data.getUint32(16, Endian.little) != glmLoraCount) return null;
    final steps = data.getUint32(20, Endian.little);
    // (copied: the file's bytes are not aligned to four, and are let go of)
    final values = Float32List(glmLoraCount);
    Uint8List.sublistView(values).setRange(0, glmLoraCount * 4, bytes, _headerBytes);
    return GlmAdapter(values, steps: steps);
  }

  /// The adapter in [folder] (the model's); null when there is none or the file is no good.
  static Future<GlmAdapter?> read(Directory folder) async {
    final file = File(p.join(folder.path, glmAdapterFile));
    try {
      if (!await file.exists()) return null;
      return fromBytes(await file.readAsBytes());
    } catch (_) {
      return null;
    }
  }

  /// Writes the adapter into [folder] as `adapter.bin`, in one move (a temporary file renamed over it: a stop in the middle leaves the
  /// old adapter, never half of a new one).
  Future<void> write(Directory folder) async {
    await folder.create(recursive: true);
    final target = File(p.join(folder.path, glmAdapterFile));
    final temporary = File('${target.path}.part');
    await temporary.writeAsBytes(toBytes(), flush: true);
    await temporary.rename(target.path);
  }

  /// The inputs of the reader's graph for this adapter: 192 values made once, to be given at every step (they are the same at every
  /// token; making them again would copy 30 MB for each). [dispose] lets them go.
  Future<GlmLoraValues> toOrtValues() async {
    final made = <String, OrtValue>{};
    try {
      for (final m in glmLoraMatrices) {
        made[m.name] = await OrtValue.fromList(view(m), m.shape);
      }
    } catch (_) {
      await GlmLoraValues(made).dispose();
      rethrow;
    }
    return GlmLoraValues(made);
  }
}

/// The inputs `lora.*` of the language model, ready to be passed to a run.
class GlmLoraValues {
  final Map<String, OrtValue> inputs;
  const GlmLoraValues(this.inputs);

  /// Inputs of zeros, which read as the model alone: one value for every shape (there are 12 of them, 2 MB all told) given to every
  /// layer, where an adapter of zeros would hold 30 MB.
  static Future<GlmLoraValues> zeros() async {
    final byShape = <String, OrtValue>{};
    final inputs = <String, OrtValue>{};
    try {
      for (final m in glmLoraMatrices) {
        inputs[m.name] = byShape['${m.rows}x${m.columns}'] ??= await OrtValue.fromList(Float32List(m.length), m.shape);
      }
    } catch (_) {
      await GlmLoraValues(inputs).dispose();
      rethrow;
    }
    return GlmLoraValues(inputs);
  }

  /// Lets go of the values (each once, though zeros share them).
  Future<void> dispose() async {
    final seen = <OrtValue>{};
    for (final v in inputs.values) {
      if (seen.add(v)) await v.dispose();
    }
    inputs.clear();
  }
}
