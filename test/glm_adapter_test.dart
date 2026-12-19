import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_adapter.dart';

void main() {
  test('the layout has 192 matrices that tile the 7,471,104 numbers with no gap', () {
    expect(glmLoraCount, 7471104);
    expect(glmLoraMatrices, hasLength(192));
    var at = 0;
    for (final m in glmLoraMatrices) {
      expect(m.offset, at, reason: m.name);
      at += m.length;
    }
    expect(at, glmLoraCount);
  });

  test('names, shapes and places of the first and the last matrices', () {
    final first = glmLoraMatrices.first, second = glmLoraMatrices[1], last = glmLoraMatrices.last, beforeLast = glmLoraMatrices[glmLoraMatrices.length - 2];
    expect([first.name, first.shape, first.offset], ['lora.0.q.a', [1536, 16], 0]);
    expect([second.name, second.shape, second.offset], ['lora.0.q.b', [16, 2048], 1536 * 16]);
    expect([beforeLast.name, beforeLast.shape], ['lora.15.down.a', [4608, 16]]);
    expect([last.name, last.shape, last.offset], ['lora.15.down.b', [16, 1536], glmLoraCount - 16 * 1536]);
    expect(glmLoraMatrices.map((m) => m.name).toSet(), hasLength(192));
    // (the sizes of the modules: o is 2048 -> 1536, gate_up 1536 -> 9216)
    expect(glmLoraMatrices.firstWhere((m) => m.name == 'lora.3.o.a').shape, [2048, 16]);
    expect(glmLoraMatrices.firstWhere((m) => m.name == 'lora.3.gate_up.b').shape, [16, 9216]);
  });

  test('a view is the matrix itself, not a copy', () {
    final a = GlmAdapter.zeros();
    final m = glmLoraMatrices[3];
    a.view(m)[5] = 7;
    expect(a.values[m.offset + 5], 7);
    expect(a.view(m).length, m.length);
  });

  test('written and read, the adapter is the same (and the steps)', () async {
    final dir = await Directory.systemTemp.createTemp('adapter_test');
    try {
      final a = GlmAdapter(Float32List.fromList(List.generate(glmLoraCount, (i) => (i % 1000) / 7)), steps: 42);
      await a.write(dir);
      expect(File('${dir.path}/adapter.bin').lengthSync(), 24 + glmLoraCount * 4);
      expect(File('${dir.path}/adapter.bin.part').existsSync(), isFalse);
      final back = (await GlmAdapter.read(dir))!;
      expect(back.steps, 42);
      expect(back.values, a.values);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('a missing, cut, or wrongly marked file is no adapter', () async {
    final good = GlmAdapter.zeros().toBytes();
    expect(GlmAdapter.fromBytes(good), isNotNull);
    expect(GlmAdapter.fromBytes(Uint8List.sublistView(good, 0, good.length - 4)), isNull);
    expect(GlmAdapter.fromBytes(Uint8List(10)), isNull);
    final wrongMagic = Uint8List.fromList(good)..[0] = 0x58;
    expect(GlmAdapter.fromBytes(wrongMagic), isNull);
    for (final (at, value) in [(8, 2), (12, 8), (16, 5)]) {
      final bad = Uint8List.fromList(good);
      ByteData.sublistView(bad).setUint32(at, value, Endian.little);
      expect(GlmAdapter.fromBytes(bad), isNull, reason: 'header field at $at');
    }
    final dir = await Directory.systemTemp.createTemp('adapter_test');
    try {
      expect(await GlmAdapter.read(dir), isNull);
      File('${dir.path}/adapter.bin').writeAsBytesSync([1, 2, 3]);
      expect(await GlmAdapter.read(dir), isNull);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('the first adapter reads as the model: every B is zero, every A is not, within 1/sqrt(in)', () {
    final a = GlmAdapter.initial(seed: 3);
    for (final m in [glmLoraMatrices[0], glmLoraMatrices[1], glmLoraMatrices.last]) {
      final v = a.view(m);
      if (m.isA) {
        expect(v.any((x) => x != 0), isTrue);
        expect(v.every((x) => x.abs() <= 1 / 39.0), isTrue, reason: 'bound for ${m.rows}');
      } else {
        expect(v.every((x) => x == 0), isTrue);
      }
    }
  });
}
