import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/llm/onnx_cuda_quant.dart';
import 'package:path/path.dart' as p;
import 'support/temp_dir.dart';

// ---- tiny ONNX protobuf builders for tests ----

void _varint(BytesBuilder b, int value) {
  var v = value;
  while ((v & ~0x7F) != 0) {
    b.addByte((v & 0x7F) | 0x80);
    v >>>= 7;
  }
  b.addByte(v);
}

void _tag(BytesBuilder b, int field, int wire) => _varint(b, (field << 3) | wire);

void _vField(BytesBuilder b, int field, int value) {
  _tag(b, field, 0);
  _varint(b, value);
}

void _bField(BytesBuilder b, int field, Uint8List bytes) {
  _tag(b, field, 2);
  _varint(b, bytes.length);
  b.add(bytes);
}

void _sField(BytesBuilder b, int field, String s) => _bField(b, field, utf8.encode(s));

Uint8List _tensor(String name, int dataType, List<int> dims, Uint8List raw) {
  final b = BytesBuilder();
  for (final d in dims) {
    _vField(b, 1, d);
  }
  _vField(b, 2, dataType);
  _sField(b, 8, name);
  _bField(b, 9, raw);
  return b.takeBytes();
}

Uint8List _intAttr(String name, int value) {
  final b = BytesBuilder();
  _sField(b, 1, name);
  _vField(b, 3, value);
  _vField(b, 20, 2);
  return b.takeBytes();
}

Uint8List _node(String name, String opType, List<String> inputs, List<String> outputs, {String domain = '', List<Uint8List> attrs = const []}) {
  final b = BytesBuilder();
  for (final i in inputs) {
    _sField(b, 1, i);
  }
  for (final o in outputs) {
    _sField(b, 2, o);
  }
  _sField(b, 3, name);
  _sField(b, 4, opType);
  for (final a in attrs) {
    _bField(b, 5, a);
  }
  if (domain.isNotEmpty) _sField(b, 7, domain);
  return b.takeBytes();
}

Uint8List _valueInfo(String name) {
  final b = BytesBuilder();
  _sField(b, 1, name);
  return b.takeBytes();
}

Uint8List _opset(String domain, int version) {
  final b = BytesBuilder();
  if (domain.isNotEmpty) _sField(b, 1, domain);
  _vField(b, 2, version);
  return b.takeBytes();
}

Uint8List _model({required List<Uint8List> nodes, required List<Uint8List> inits, List<String> inputs = const ['x'], List<Uint8List>? opsets}) {
  final g = BytesBuilder();
  for (final n in nodes) {
    _bField(g, 1, n);
  }
  for (final t in inits) {
    _bField(g, 5, t);
  }
  for (final inp in inputs) {
    _bField(g, 11, _valueInfo(inp));
  }
  final m = BytesBuilder();
  _vField(m, 1, 8);
  _bField(m, 7, g.takeBytes());
  for (final o in opsets ?? [_opset('', 13)]) {
    _bField(m, 8, o);
  }
  return m.takeBytes();
}

/// Extracts `(opType, domain, inputs, outputs)` for every node in a serialized ModelProto.
List<({String op, String domain, List<String> inputs, List<String> outputs})> _readNodes(Uint8List modelBytes) {
  List<(int, int, int, Uint8List)> parse(Uint8List d) {
    final out = <(int, int, int, Uint8List)>[];
    var i = 0;
    while (i < d.length) {
      var tag = 0, sh = 0;
      while (true) {
        final c = d[i++];
        tag |= (c & 0x7F) << sh;
        if ((c & 0x80) == 0) break;
        sh += 7;
      }
      final num = tag >>> 3, wire = tag & 7;
      if (wire == 0) {
        var v = 0, s2 = 0;
        while (true) {
          final c = d[i++];
          v |= (c & 0x7F) << s2;
          if ((c & 0x80) == 0) break;
          s2 += 7;
        }
        out.add((num, wire, v, Uint8List(0)));
      } else if (wire == 2) {
        var len = 0, s2 = 0;
        while (true) {
          final c = d[i++];
          len |= (c & 0x7F) << s2;
          if ((c & 0x80) == 0) break;
          s2 += 7;
        }
        out.add((num, wire, 0, Uint8List.sublistView(d, i, i + len)));
        i += len;
      } else if (wire == 5) {
        out.add((num, wire, 0, Uint8List.sublistView(d, i, i + 4)));
        i += 4;
      } else if (wire == 1) {
        out.add((num, wire, 0, Uint8List.sublistView(d, i, i + 8)));
        i += 8;
      }
    }
    return out;
  }

  final gBytes = parse(modelBytes).firstWhere((f) => f.$1 == 7).$4;
  return [
    for (final f in parse(gBytes).where((f) => f.$1 == 1))
      () {
        var op = '', dom = '';
        final ins = <String>[], outs = <String>[];
        for (final nf in parse(f.$4)) {
          if (nf.$1 == 1) ins.add(utf8.decode(nf.$4));
          if (nf.$1 == 2) outs.add(utf8.decode(nf.$4));
          if (nf.$1 == 4) op = utf8.decode(nf.$4);
          if (nf.$1 == 7) dom = utf8.decode(nf.$4);
        }
        return (op: op, domain: dom, inputs: ins, outputs: outs);
      }(),
  ];
}

void main() {
  test('returns null for models without MatMulInteger or ConvInteger', () {
    final m = _model(nodes: [_node('mm', 'MatMul', ['x', 'w'], ['y'])], inits: []);
    expect(rewriteDynamicInt8ForCuda(m), isNull);
  });

  test('rewrites DynamicQuantizeLinear + MatMulInteger into com.microsoft MatMulNBits when K % blockSize == 0', () {
    const k = 128, n = 4;
    final bData = Uint8List.fromList([for (var i = 0; i < k * n; i++) ((i % 7) - 3) & 0xFF]); // signed int8
    final scales = Float32List.fromList([0.1, 0.2, 0.3, 0.4]);
    final zp = Uint8List.fromList([0, 0, 0, 0]);
    final m = _model(
      nodes: [
        _node('dql', 'DynamicQuantizeLinear', ['x'], ['xq', 'xs', 'xz']),
        _node('sm', 'Mul', ['xs', 'bs'], ['s_ab']),
        _node('mmi', 'MatMulInteger', ['xq', 'bq', 'xz', 'bz'], ['yi']),
        _node('cast', 'Cast', ['yi'], ['yf'], attrs: [_intAttr('to', 1)]),
        _node('om', 'Mul', ['yf', 's_ab'], ['y']),
      ],
      inits: [
        _tensor('bq', 3, [k, n], bData),
        _tensor('bs', 1, [n], scales.buffer.asUint8List()),
        _tensor('bz', 3, [n], zp),
      ],
    );
    final out = rewriteDynamicInt8ForCuda(m, blockSize: 128);
    expect(out, isNotNull);
    final nodes = _readNodes(out!);
    expect(nodes.map((e) => e.op).toList(), ['MatMulNBits']);
    expect(nodes.single.domain, 'com.microsoft');
    expect(nodes.single.inputs.first, 'x');
    expect(nodes.single.outputs, ['y']);
  });

  test('falls back to DequantizeLinear + MatMul when K % blockSize != 0', () {
    const k = 10, n = 2;
    final bData = Uint8List(k * n);
    final scales = Float32List.fromList([0.5, 0.25]);
    final m = _model(
      nodes: [
        _node('dql', 'DynamicQuantizeLinear', ['x'], ['xq', 'xs', 'xz']),
        _node('sm', 'Mul', ['xs', 'bs'], ['s_ab']),
        _node('mmi', 'MatMulInteger', ['xq', 'bq', 'xz', 'bz'], ['yi']),
        _node('cast', 'Cast', ['yi'], ['yf'], attrs: [_intAttr('to', 1)]),
        _node('om', 'Mul', ['yf', 's_ab'], ['y']),
      ],
      inits: [
        _tensor('bq', 3, [k, n], bData),
        _tensor('bs', 1, [n], scales.buffer.asUint8List()),
        _tensor('bz', 3, [n], Uint8List(n)),
      ],
    );
    final out = rewriteDynamicInt8ForCuda(m, blockSize: 128);
    expect(out, isNotNull);
    final nodes = _readNodes(out!);
    expect(nodes.map((e) => e.op).toList(), ['DequantizeLinear', 'MatMul']);
    expect(nodes.last.inputs.first, 'x');
    expect(nodes.last.outputs, ['y']);
  });

  test('rewrites DynamicQuantizeLinear + ConvInteger into DequantizeLinear + Conv', () {
    final wData = Uint8List(8);
    final scales = Float32List.fromList([0.2, 0.4]);
    final m = _model(
      nodes: [
        _node('dql', 'DynamicQuantizeLinear', ['x'], ['xq', 'xs', 'xz']),
        _node('sm', 'Mul', ['xs', 'ws'], ['s_xw']),
        _node('ci', 'ConvInteger', ['xq', 'wq', 'xz', 'wz'], ['yi']),
        _node('cast', 'Cast', ['yi'], ['yf'], attrs: [_intAttr('to', 1)]),
        _node('om', 'Mul', ['yf', 's_xw'], ['y']),
      ],
      inits: [
        _tensor('wq', 3, [2, 1, 2, 2], wData),
        _tensor('ws', 1, [2, 1, 1], scales.buffer.asUint8List()),
        _tensor('wz', 3, [2], Uint8List(2)),
      ],
    );
    final out = rewriteDynamicInt8ForCuda(m);
    expect(out, isNotNull);
    final nodes = _readNodes(out!);
    expect(nodes.map((e) => e.op).toList(), ['DequantizeLinear', 'Conv']);
    expect(nodes.last.inputs.first, 'x');
    expect(nodes.last.outputs, ['y']);
  });

  test('onnxPrepareForCuda caches rewritten output and falls back safely on corrupt input', () async {
    final tmp = await Directory.systemTemp.createTemp('cuda_quant_test_');
    addTearDown(() => deleteTree(tmp));
    final cache = Directory(p.join(tmp.path, 'cache'));
    final src = File(p.join(tmp.path, 'encoder.onnx'));
    final m = _model(
      nodes: [
        _node('dql', 'DynamicQuantizeLinear', ['x'], ['xq', 'xs', 'xz']),
        _node('sm', 'Mul', ['xs', 'bs'], ['s_ab']),
        _node('mmi', 'MatMulInteger', ['xq', 'bq', 'xz', 'bz'], ['yi']),
        _node('cast', 'Cast', ['yi'], ['yf'], attrs: [_intAttr('to', 1)]),
        _node('om', 'Mul', ['yf', 's_ab'], ['y']),
      ],
      inits: [
        _tensor('bq', 3, [128, 2], Uint8List(256)),
        _tensor('bs', 1, [2], Float32List.fromList([0.1, 0.2]).buffer.asUint8List()),
        _tensor('bz', 3, [2], Uint8List(2)),
      ],
    );
    await src.writeAsBytes(m);
    final first = await onnxPrepareForCuda(src.path, cacheRoot: cache);
    expect(first, isNot(src.path));
    expect(File(first).existsSync(), isTrue);
    final second = await onnxPrepareForCuda(src.path, cacheRoot: cache);
    expect(second, first);

    final bad = File(p.join(tmp.path, 'bad.onnx'))..writeAsBytesSync([0xFF, 0xFF, 0xFF]);
    expect(await onnxPrepareForCuda(bad.path, cacheRoot: cache), bad.path);
  });
}
