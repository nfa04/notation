import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// ONNX TensorProto.DataType values
const _dtFloat = 1;
const _dtUint8 = 2;
const _dtInt8 = 3;
const _dtInt32 = 6;

// ONNX AttributeProto.AttributeType values
const _attrInt = 2;
const _attrTensor = 4;

// Cache of original path -> (stamp, prepared path) so repeated session opens avoid re-parsing the file.
final Map<String, ({String stamp, String prepared})> _preparedMemo = {};

/// Returns a CUDA-friendly path for the model at [path].
///
/// Legacy dynamic-int8 ONNX models (such as the published TexTeller `encoder.onnx`) use `DynamicQuantizeLinear`, `MatMulInteger`,
/// and `ConvInteger`, which ONNX Runtime's CUDA execution provider lacks kernels for (~80% CPU fallback, heavy `Memcpy` thrashing,
/// and quantization-boundary drift). When such nodes are found, this rewrites the graph into weight-only `com.microsoft::MatMulNBits`
/// (8-bit) + `DequantizeLinear` + `Conv` (or `DequantizeLinear` + `MatMul` when `K % blockSize != 0`), caches it atomically under
/// `<appCache>/cuda_nb8/`, and returns the cached path. Models without those nodes (e.g. `vision.onnx` using `MatMulNBits`, fp16,
/// fp32) are returned unchanged. On any error, logs and falls back to [path].
Future<String> onnxPrepareForCuda(String path, {Directory? cacheRoot, int blockSize = 128}) async {
  try {
    final file = File(path);
    if (!await file.exists()) return path;
    final stat = await file.stat();
    final stamp = '${stat.size}-${stat.modified.millisecondsSinceEpoch}-$blockSize';
    final memo = _preparedMemo[path];
    if (memo != null && memo.stamp == stamp && (memo.prepared == path || await File(memo.prepared).exists())) {
      return memo.prepared;
    }
    final safeName = path.split(RegExp(r'[/\\]')).reversed.take(2).toList().reversed.join('_').replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final root = cacheRoot ?? Directory(p.join((await getApplicationCacheDirectory()).path, 'cuda_nb8'));
    final cached = File(p.join(root.path, '$safeName-$stamp.onnx'));
    if (await cached.exists()) {
      _preparedMemo[path] = (stamp: stamp, prepared: cached.path);
      return cached.path;
    }
    // External-data graphs (e.g. .onnx.data) are not rewritten here; only self-contained dynamic-int8 files need rewriting.
    if (await File('$path.data').exists()) {
      _preparedMemo[path] = (stamp: stamp, prepared: path);
      return path;
    }
    final bytes = await file.readAsBytes();
    final rewritten = rewriteDynamicInt8ForCuda(bytes, blockSize: blockSize);
    if (rewritten == null) {
      _preparedMemo[path] = (stamp: stamp, prepared: path);
      return path;
    }
    await root.create(recursive: true);
    final tmp = File('${cached.path}.tmp.$pid');
    await tmp.writeAsBytes(rewritten, flush: true);
    await tmp.rename(cached.path);
    _preparedMemo[path] = (stamp: stamp, prepared: cached.path);
    debugPrint('onnx: rewrote dynamic-int8 model $safeName for CUDA (${bytes.length} -> ${rewritten.length} bytes)');
    return cached.path;
  } catch (e) {
    debugPrint('onnx: could not rewrite $path for CUDA ($e); using original');
    return path;
  }
}

/// Rewrites dynamic-int8 `MatMulInteger` / `ConvInteger` patterns in [modelBytes] into CUDA-native `com.microsoft::MatMulNBits`
/// (8-bit) and `DequantizeLinear` + `Conv` (or `DequantizeLinear` + `MatMul` if `K % blockSize != 0`).
/// Returns `null` when the model contains no `MatMulInteger` or `ConvInteger` nodes or nothing could be rewritten.
Uint8List? rewriteDynamicInt8ForCuda(Uint8List modelBytes, {int blockSize = 128}) {
  if (blockSize <= 0) throw ArgumentError.value(blockSize, 'blockSize', 'must be positive');
  final modelFields = _parseFields(modelBytes);
  final graphIdx = modelFields.indexWhere((f) => f.number == 7 && f.wireType == 2);
  if (graphIdx < 0) return null;

  final graphFields = _parseFields(modelFields[graphIdx].bytes);

  // Quick check: bail out before decoding tensors if there are no MatMulInteger / ConvInteger nodes.
  final nodes = <_Node>[];
  var hasDynamicInt8 = false;
  for (final f in graphFields) {
    if (f.number == 1 && f.wireType == 2) {
      final n = _Node.parse(f.bytes);
      if (n.opType == 'MatMulInteger' || n.opType == 'ConvInteger') hasDynamicInt8 = true;
      nodes.add(n);
    }
  }
  if (!hasDynamicInt8) return null;

  final inits = <String, _Tensor>{};
  final initOrder = <String>[];
  final graphInputs = <String>{};
  final otherGraphFields = <_Field>[];
  for (final f in graphFields) {
    if (f.number == 1 && f.wireType == 2) {
      continue;
    } else if (f.number == 5 && f.wireType == 2) {
      final t = _Tensor.parse(f.bytes);
      if (t.name.isNotEmpty && !inits.containsKey(t.name)) initOrder.add(t.name);
      inits[t.name] = t;
    } else if (f.number == 11 && f.wireType == 2) {
      final viFields = _parseFields(f.bytes);
      final nameField = viFields.where((x) => x.number == 1 && x.wireType == 2).firstOrNull;
      if (nameField != null) graphInputs.add(utf8.decode(nameField.bytes));
      otherGraphFields.add(f);
    } else if (f.number == 13 && f.wireType == 2) {
      // Drop stale value_info so ONNX Runtime re-infers shapes and types cleanly.
      continue;
    } else {
      otherGraphFields.add(f);
    }
  }

  final producer = <String, _Node>{};
  final consumers = <String, List<_Node>>{};
  for (final n in nodes) {
    for (final out in n.outputs) {
      if (out.isNotEmpty) producer[out] = n;
    }
    for (final inp in n.inputs) {
      if (inp.isNotEmpty) (consumers[inp] ??= []).add(n);
    }
  }

  _Tensor? getConst(String name) {
    final init = inits[name];
    if (init != null) return init;
    final pn = producer[name];
    if (pn != null && pn.opType == 'Constant') {
      return pn.constantTensor();
    }
    return null;
  }

  final dropNodes = <_Node>{};
  final dropInits = <String>{};
  final newNodes = <_Node>[];
  final newInits = <_Tensor>[];
  var rewritten = 0;
  var addedMsOpset = false;

  for (final n in nodes) {
    if (n.opType == 'MatMulInteger' && n.inputs.length >= 2 && n.outputs.isNotEmpty) {
      final aDql = producer[n.inputs[0]];
      if (aDql == null || aDql.opType != 'DynamicQuantizeLinear' || aDql.inputs.isEmpty || aDql.outputs.length < 2) continue;
      final origA = aDql.inputs[0];
      final aScale = aDql.outputs[1];
      final bQName = n.inputs[1];
      final bZpName = n.inputs.length > 3 && n.inputs[3].isNotEmpty ? n.inputs[3] : null;
      final bQ = getConst(bQName);
      if (bQ == null || bQ.dims.length != 2 || (bQ.dataType != _dtInt8 && bQ.dataType != _dtUint8)) continue;
      final bZp = bZpName != null ? getConst(bZpName) : null;
      if (bZpName != null && bZp == null) continue;

      final casts = consumers[n.outputs[0]] ?? const [];
      if (casts.length != 1 || casts[0].opType != 'Cast' || casts[0].outputs.isEmpty) continue;
      final castN = casts[0];
      final muls = consumers[castN.outputs[0]] ?? const [];
      if (muls.length != 1 || muls[0].opType != 'Mul' || muls[0].inputs.length != 2 || muls[0].outputs.isEmpty) continue;
      final outMul = muls[0];
      final otherScaleName = outMul.inputs[0] == castN.outputs[0] ? outMul.inputs[1] : outMul.inputs[0];
      final scaleMul = producer[otherScaleName];
      if (scaleMul == null || scaleMul.opType != 'Mul' || scaleMul.inputs.length != 2) continue;
      if (scaleMul.inputs[0] != aScale && scaleMul.inputs[1] != aScale) continue;
      final bScaleName = scaleMul.inputs[0] == aScale ? scaleMul.inputs[1] : scaleMul.inputs[0];
      final bScale = getConst(bScaleName);
      if (bScale == null) continue;

      final k = bQ.dims[0];
      final nDim = bQ.dims[1];
      final bScaleF32 = bScale.asFloat32();

      if (k % blockSize == 0 && (bScaleF32.length == 1 || bScaleF32.length == nDim)) {
        final nBlocks = k ~/ blockSize;
        final bRaw = bQ.asBytes();
        if (bRaw.length != k * nDim) continue;
        final bSigned = bQ.dataType == _dtInt8;
        final bNb = Uint8List(nDim * nBlocks * blockSize);
        for (var col = 0; col < nDim; col++) {
          final colBase = col * k;
          for (var row = 0; row < k; row++) {
            final v = bRaw[row * nDim + col];
            bNb[colBase + row] = bSigned ? ((v + 128) & 0xFF) : v;
          }
        }
        final scales = Float32List(nDim * nBlocks);
        final zps = Uint8List(nDim * nBlocks);
        final zpVals = bZp?.asIntList() ?? const [0];
        final zpSigned = bZp == null || bZp.dataType == _dtInt8;
        for (var col = 0; col < nDim; col++) {
          final s = bScaleF32.length == 1 ? bScaleF32[0] : bScaleF32[col];
          final zRaw = zpVals.length == 1 ? zpVals[0] : (col < zpVals.length ? zpVals[col] : 0);
          final zU8 = zpSigned ? ((zRaw + 128) & 0xFF) : (zRaw & 0xFF);
          final base = col * nBlocks;
          for (var blk = 0; blk < nBlocks; blk++) {
            scales[base + blk] = s;
            zps[base + blk] = zU8;
          }
        }
        final bNbName = '${n.name}_nb_B';
        final sNbName = '${n.name}_nb_S';
        final zNbName = '${n.name}_nb_Z';
        newInits.add(_Tensor.raw(bNbName, _dtUint8, [nDim, nBlocks, blockSize], bNb));
        newInits.add(_Tensor.raw(sNbName, _dtFloat, [nDim * nBlocks], scales.buffer.asUint8List()));
        newInits.add(_Tensor.raw(zNbName, _dtUint8, [nDim * nBlocks], zps));
        newNodes.add(_Node(
          inputs: [origA, bNbName, sNbName, zNbName],
          outputs: [outMul.outputs[0]],
          name: '${n.name}_nbits',
          opType: 'MatMulNBits',
          domain: 'com.microsoft',
          attrs: [
            _encodeIntAttr('K', k),
            _encodeIntAttr('N', nDim),
            _encodeIntAttr('bits', 8),
            _encodeIntAttr('block_size', blockSize),
          ],
        ));
        dropInits.add(bQName);
        addedMsOpset = true;
      } else {
        final dqOut = '${n.name}_b_dq';
        final dqIn = [bQName, bScaleName, ?bZpName];
        final dqAttrs = (bScale.dims.length == 1 && bScale.dims[0] > 1) ? [_encodeIntAttr('axis', 1)] : const <Uint8List>[];
        newNodes.add(_Node(inputs: dqIn, outputs: [dqOut], name: '${n.name}_dq', opType: 'DequantizeLinear', domain: '', attrs: dqAttrs));
        newNodes.add(_Node(inputs: [origA, dqOut], outputs: [outMul.outputs[0]], name: '${n.name}_mm_fp32', opType: 'MatMul', domain: '', attrs: const []));
      }
      dropNodes.addAll([n, castN, outMul, scaleMul]);
      rewritten++;
    } else if (n.opType == 'ConvInteger' && n.inputs.length >= 2 && n.outputs.isNotEmpty) {
      final xDql = producer[n.inputs[0]];
      if (xDql == null || xDql.opType != 'DynamicQuantizeLinear' || xDql.inputs.isEmpty || xDql.outputs.length < 2) continue;
      final origX = xDql.inputs[0];
      final xScale = xDql.outputs[1];
      final wQName = n.inputs[1];
      final wZpName = n.inputs.length > 3 && n.inputs[3].isNotEmpty ? n.inputs[3] : null;
      final wQ = getConst(wQName);
      if (wQ == null || (wQ.dataType != _dtInt8 && wQ.dataType != _dtUint8)) continue;
      final wZp = wZpName != null ? getConst(wZpName) : null;
      if (wZpName != null && wZp == null) continue;

      final casts = consumers[n.outputs[0]] ?? const [];
      if (casts.length != 1 || casts[0].opType != 'Cast' || casts[0].outputs.isEmpty) continue;
      final castN = casts[0];
      final muls = consumers[castN.outputs[0]] ?? const [];
      if (muls.length != 1 || muls[0].opType != 'Mul' || muls[0].inputs.length != 2 || muls[0].outputs.isEmpty) continue;
      final outMul = muls[0];
      final otherScaleName = outMul.inputs[0] == castN.outputs[0] ? outMul.inputs[1] : outMul.inputs[0];
      final scaleMul = producer[otherScaleName];
      if (scaleMul == null || scaleMul.opType != 'Mul' || scaleMul.inputs.length != 2) continue;
      if (scaleMul.inputs[0] != xScale && scaleMul.inputs[1] != xScale) continue;
      final wScaleName = scaleMul.inputs[0] == xScale ? scaleMul.inputs[1] : scaleMul.inputs[0];
      final wScale = getConst(wScaleName);
      if (wScale == null) continue;

      final wScaleF32 = wScale.asFloat32();
      final wsName = '${n.name}_ws';
      final isPerChannel = wScaleF32.length > 1;
      newInits.add(_Tensor.raw(wsName, _dtFloat, isPerChannel ? [wScaleF32.length] : const [], wScaleF32.buffer.asUint8List()));
      final dqIn = [wQName, wsName];
      if (wZp != null) {
        final wzName = '${n.name}_wz';
        final zBytes = wZp.asBytes();
        final zpPerChannel = zBytes.length > 1;
        newInits.add(_Tensor.raw(wzName, wQ.dataType, zpPerChannel ? [zBytes.length] : const [], zBytes));
        dqIn.add(wzName);
      }
      final dqAttrs = isPerChannel ? [_encodeIntAttr('axis', 0)] : const <Uint8List>[];
      final dqOut = '${n.name}_w_dq';
      newNodes.add(_Node(inputs: dqIn, outputs: [dqOut], name: '${n.name}_dq', opType: 'DequantizeLinear', domain: '', attrs: dqAttrs));
      newNodes.add(_Node(inputs: [origX, dqOut], outputs: [outMul.outputs[0]], name: '${n.name}_conv_fp32', opType: 'Conv', domain: '', attrs: n.attrs));
      dropNodes.addAll([n, castN, outMul, scaleMul]);
      rewritten++;
    }
  }

  if (rewritten == 0) return null;

  // Drop orphaned DynamicQuantizeLinear nodes (those whose outputs are no longer read by any remaining node).
  final stillKept = <_Node>[...nodes.where((n) => !dropNodes.contains(n)), ...newNodes];
  final consumedByKept = <String>{};
  for (final n in stillKept) {
    if (n.opType == 'DynamicQuantizeLinear') continue;
    for (final inp in n.inputs) {
      if (inp.isNotEmpty) consumedByKept.add(inp);
    }
  }
  final finalNodes = [
    for (final n in stillKept)
      if (n.opType != 'DynamicQuantizeLinear' || n.outputs.any(consumedByKept.contains)) n,
  ];

  final ordered = _topoSort(finalNodes, {
    ...graphInputs,
    ...inits.keys.where((k) => !dropInits.contains(k)),
    for (final t in newInits) t.name,
  });

  // Rebuild GraphProto bytes
  final gOut = BytesBuilder(copy: false);
  for (final n in ordered) {
    _writeLengthDelimited(gOut, 1, n.encode());
  }
  for (final name in initOrder) {
    if (!dropInits.contains(name)) _writeLengthDelimited(gOut, 5, inits[name]!.rawFieldBytes!);
  }
  for (final t in newInits) {
    _writeLengthDelimited(gOut, 5, t.encode());
  }
  for (final f in otherGraphFields) {
    f.writeTo(gOut);
  }

  // Rebuild ModelProto bytes (adding com.microsoft opset v1 if needed)
  final mOut = BytesBuilder(copy: false);
  var hasMsOpset = false;
  for (final f in modelFields) {
    if (f.number == 8 && f.wireType == 2) {
      final opFields = _parseFields(f.bytes);
      final dom = opFields.where((x) => x.number == 1 && x.wireType == 2).firstOrNull;
      if (dom != null && utf8.decode(dom.bytes) == 'com.microsoft') hasMsOpset = true;
    }
  }
  for (final f in modelFields) {
    if (f.number == 7 && f.wireType == 2) {
      _writeLengthDelimited(mOut, 7, gOut.takeBytes());
    } else {
      f.writeTo(mOut);
    }
  }
  if (addedMsOpset && !hasMsOpset) {
    final op = BytesBuilder(copy: false);
    _writeLengthDelimited(op, 1, utf8.encode('com.microsoft'));
    _writeVarintField(op, 2, 1);
    _writeLengthDelimited(mOut, 8, op.takeBytes());
  }
  return mOut.takeBytes();
}

List<_Node> _topoSort(List<_Node> nodes, Set<String> initialReady) {
  final ready = <String>{...initialReady};
  final producedBy = <String, int>{};
  final waiters = <String, List<int>>{};
  final remaining = List<int>.filled(nodes.length, 0);
  final queue = <int>[];

  for (var i = 0; i < nodes.length; i++) {
    for (final out in nodes[i].outputs) {
      if (out.isNotEmpty) producedBy[out] = i;
    }
  }
  for (var i = 0; i < nodes.length; i++) {
    final missing = <String>{};
    for (final inp in nodes[i].inputs) {
      if (inp.isNotEmpty && !ready.contains(inp) && producedBy.containsKey(inp)) missing.add(inp);
    }
    remaining[i] = missing.length;
    if (remaining[i] == 0) {
      queue.add(i);
    } else {
      for (final m in missing) {
        (waiters[m] ??= []).add(i);
      }
    }
  }
  final ordered = <_Node>[];
  var head = 0;
  final emitted = List<bool>.filled(nodes.length, false);
  while (head < queue.length) {
    final idx = queue[head++];
    if (emitted[idx]) continue;
    emitted[idx] = true;
    final n = nodes[idx];
    ordered.add(n);
    for (final out in n.outputs) {
      if (out.isEmpty || !ready.add(out)) continue;
      final list = waiters.remove(out);
      if (list == null) continue;
      for (final w in list) {
        if (--remaining[w] == 0) queue.add(w);
      }
    }
  }
  if (ordered.length < nodes.length) {
    for (var i = 0; i < nodes.length; i++) {
      if (!emitted[i]) ordered.add(nodes[i]);
    }
  }
  return ordered;
}

// ---- minimal zero-copy protobuf reader/writer ----

class _Field {
  final int number;
  final int wireType;
  final int varint;
  final Uint8List bytes; // for wireType == 2 (payload) or 1/5 (fixed bytes)
  const _Field(this.number, this.wireType, this.varint, this.bytes);

  void writeTo(BytesBuilder out) {
    _writeTag(out, number, wireType);
    if (wireType == 0) {
      _writeVarint(out, varint);
    } else if (wireType == 2) {
      _writeVarint(out, bytes.length);
      out.add(bytes);
    } else {
      out.add(bytes);
    }
  }
}

final Uint8List _empty = Uint8List(0);

List<_Field> _parseFields(Uint8List data) {
  final out = <_Field>[];
  var i = 0;
  while (i < data.length) {
    final (tag, next) = _readVarint(data, i);
    i = next;
    final number = tag >>> 3;
    final wire = tag & 7;
    if (wire == 0) {
      final (v, n2) = _readVarint(data, i);
      i = n2;
      out.add(_Field(number, 0, v, _empty));
    } else if (wire == 1) {
      out.add(_Field(number, 1, 0, Uint8List.sublistView(data, i, i + 8)));
      i += 8;
    } else if (wire == 2) {
      final (len, n2) = _readVarint(data, i);
      i = n2;
      out.add(_Field(number, 2, 0, Uint8List.sublistView(data, i, i + len)));
      i += len;
    } else if (wire == 5) {
      out.add(_Field(number, 5, 0, Uint8List.sublistView(data, i, i + 4)));
      i += 4;
    } else {
      throw FormatException('unsupported protobuf wire type $wire at field $number');
    }
  }
  return out;
}

(int, int) _readVarint(Uint8List data, int i) {
  var result = 0;
  var shift = 0;
  while (i < data.length) {
    final b = data[i++];
    result |= (b & 0x7F) << shift;
    if ((b & 0x80) == 0) return (result, i);
    shift += 7;
  }
  throw const FormatException('truncated protobuf varint');
}

void _writeVarint(BytesBuilder out, int value) {
  var v = value;
  while ((v & ~0x7F) != 0) {
    out.addByte((v & 0x7F) | 0x80);
    v >>>= 7;
  }
  out.addByte(v);
}

void _writeTag(BytesBuilder out, int field, int wireType) => _writeVarint(out, (field << 3) | wireType);

void _writeVarintField(BytesBuilder out, int field, int value) {
  _writeTag(out, field, 0);
  _writeVarint(out, value);
}

void _writeLengthDelimited(BytesBuilder out, int field, Uint8List bytes) {
  _writeTag(out, field, 2);
  _writeVarint(out, bytes.length);
  out.add(bytes);
}

Uint8List _encodeIntAttr(String name, int value) {
  final out = BytesBuilder(copy: false);
  _writeLengthDelimited(out, 1, utf8.encode(name));
  _writeVarintField(out, 3, value);
  _writeVarintField(out, 20, _attrInt);
  return out.takeBytes();
}

class _Node {
  final List<String> inputs;
  final List<String> outputs;
  final String name;
  final String opType;
  final String domain;
  final List<Uint8List> attrs;

  const _Node({required this.inputs, required this.outputs, required this.name, required this.opType, required this.domain, required this.attrs});

  static _Node parse(Uint8List data) {
    final inputs = <String>[];
    final outputs = <String>[];
    var name = '';
    var opType = '';
    var domain = '';
    final attrs = <Uint8List>[];
    for (final f in _parseFields(data)) {
      if (f.number == 1 && f.wireType == 2) {
        inputs.add(utf8.decode(f.bytes));
      } else if (f.number == 2 && f.wireType == 2) {
        outputs.add(utf8.decode(f.bytes));
      } else if (f.number == 3 && f.wireType == 2) {
        name = utf8.decode(f.bytes);
      } else if (f.number == 4 && f.wireType == 2) {
        opType = utf8.decode(f.bytes);
      } else if (f.number == 5 && f.wireType == 2) {
        attrs.add(f.bytes);
      } else if (f.number == 7 && f.wireType == 2) {
        domain = utf8.decode(f.bytes);
      }
    }
    return _Node(inputs: inputs, outputs: outputs, name: name, opType: opType, domain: domain, attrs: attrs);
  }

  _Tensor? constantTensor() {
    for (final a in attrs) {
      String? aName;
      int? aType;
      Uint8List? tBytes;
      for (final f in _parseFields(a)) {
        if (f.number == 1 && f.wireType == 2) {
          aName = utf8.decode(f.bytes);
        } else if (f.number == 20 && f.wireType == 0) {
          aType = f.varint;
        } else if (f.number == 5 && f.wireType == 2) {
          tBytes = f.bytes;
        }
      }
      if (aName == 'value' && tBytes != null && (aType == null || aType == _attrTensor)) {
        return _Tensor.parse(tBytes);
      }
    }
    return null;
  }

  Uint8List encode() {
    final out = BytesBuilder(copy: false);
    for (final inp in inputs) {
      _writeLengthDelimited(out, 1, utf8.encode(inp));
    }
    for (final o in outputs) {
      _writeLengthDelimited(out, 2, utf8.encode(o));
    }
    if (name.isNotEmpty) _writeLengthDelimited(out, 3, utf8.encode(name));
    _writeLengthDelimited(out, 4, utf8.encode(opType));
    for (final a in attrs) {
      _writeLengthDelimited(out, 5, a);
    }
    if (domain.isNotEmpty) _writeLengthDelimited(out, 7, utf8.encode(domain));
    return out.takeBytes();
  }
}

class _Tensor {
  final String name;
  final int dataType;
  final List<int> dims;
  final Uint8List? rawData;
  final List<double> floatData;
  final List<int> int32Data;
  final Uint8List? rawFieldBytes;

  const _Tensor({
    required this.name,
    required this.dataType,
    required this.dims,
    this.rawData,
    this.floatData = const [],
    this.int32Data = const [],
    this.rawFieldBytes,
  });

  factory _Tensor.raw(String name, int dataType, List<int> dims, Uint8List rawData) =>
      _Tensor(name: name, dataType: dataType, dims: dims, rawData: rawData);

  static _Tensor parse(Uint8List data) {
    var name = '';
    var dataType = 0;
    final dims = <int>[];
    Uint8List? rawData;
    final floatData = <double>[];
    final int32Data = <int>[];
    for (final f in _parseFields(data)) {
      if (f.number == 1) {
        if (f.wireType == 0) {
          dims.add(f.varint);
        } else if (f.wireType == 2) {
          var i = 0;
          while (i < f.bytes.length) {
            final (v, n) = _readVarint(f.bytes, i);
            dims.add(v);
            i = n;
          }
        }
      } else if (f.number == 2 && f.wireType == 0) {
        dataType = f.varint;
      } else if (f.number == 4) {
        if (f.wireType == 5) {
          floatData.add(ByteData.sublistView(f.bytes).getFloat32(0, Endian.little));
        } else if (f.wireType == 2) {
          final bd = ByteData.sublistView(f.bytes);
          for (var i = 0; i + 4 <= f.bytes.length; i += 4) {
            floatData.add(bd.getFloat32(i, Endian.little));
          }
        }
      } else if (f.number == 5) {
        if (f.wireType == 0) {
          int32Data.add(f.varint);
        } else if (f.wireType == 2) {
          var i = 0;
          while (i < f.bytes.length) {
            final (v, n) = _readVarint(f.bytes, i);
            int32Data.add(v);
            i = n;
          }
        }
      } else if (f.number == 8 && f.wireType == 2) {
        name = utf8.decode(f.bytes);
      } else if (f.number == 9 && f.wireType == 2) {
        rawData = f.bytes;
      }
    }
    return _Tensor(name: name, dataType: dataType, dims: dims, rawData: rawData, floatData: floatData, int32Data: int32Data, rawFieldBytes: data);
  }

  Uint8List asBytes() {
    if (rawData != null) return rawData!;
    if (int32Data.isNotEmpty) return Uint8List.fromList([for (final v in int32Data) v & 0xFF]);
    return _empty;
  }

  List<int> asIntList() {
    if (rawData != null) {
      if (dataType == _dtInt8) return [for (final b in rawData!) b.toSigned(8)];
      if (dataType == _dtUint8) return rawData!;
      if (dataType == _dtInt32) {
        final bd = ByteData.sublistView(rawData!);
        return [for (var i = 0; i + 4 <= rawData!.length; i += 4) bd.getInt32(i, Endian.little)];
      }
    }
    if (int32Data.isNotEmpty) {
      if (dataType == _dtInt8) return [for (final v in int32Data) (v & 0xFF).toSigned(8)];
      return int32Data;
    }
    return const [];
  }

  Float32List asFloat32() {
    if (rawData != null && dataType == _dtFloat) {
      final count = rawData!.length ~/ 4;
      final out = Float32List(count);
      final bd = ByteData.sublistView(rawData!);
      for (var i = 0; i < count; i++) {
        out[i] = bd.getFloat32(i * 4, Endian.little);
      }
      return out;
    }
    if (floatData.isNotEmpty) return Float32List.fromList(floatData);
    return Float32List(0);
  }

  Uint8List encode() {
    final out = BytesBuilder(copy: false);
    for (final d in dims) {
      _writeVarintField(out, 1, d);
    }
    _writeVarintField(out, 2, dataType);
    if (name.isNotEmpty) _writeLengthDelimited(out, 8, utf8.encode(name));
    if (rawData != null) _writeLengthDelimited(out, 9, rawData!);
    return out.takeBytes();
  }
}
