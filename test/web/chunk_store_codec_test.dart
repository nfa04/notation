import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/web/chunk_store_codec.dart';

class _InjectedStorageError implements Exception {
  final String message;
  _InjectedStorageError(this.message);
  @override
  String toString() => 'InjectedStorageError: $message';
}

class FakeChunkStorageAdapter implements ChunkStorageAdapter {
  final Map<String, Object> data = {};
  final List<String> ops = [];

  int putBytesCalls = 0;
  int putMarkerCalls = 0;
  int? failOnPutBytesCall;
  int? failOnPutMarkerCall;

  void resetCounters() {
    putBytesCalls = 0;
    putMarkerCalls = 0;
    failOnPutBytesCall = null;
    failOnPutMarkerCall = null;
  }

  @override
  Future<Object?> getRaw(String key) async {
    ops.add('get:$key');
    final value = data[key];
    if (value is Uint8List) {
      return Uint8List.fromList(value);
    }
    return value;
  }

  @override
  Future<void> putRawBytes(String key, Uint8List bytes) async {
    putBytesCalls++;
    ops.add('putBytes:$key:${bytes.length}');
    if (failOnPutBytesCall != null && putBytesCalls == failOnPutBytesCall) {
      throw _InjectedStorageError('putRawBytes failed at call $putBytesCalls');
    }
    data[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> putRawMarker(String key, String marker) async {
    putMarkerCalls++;
    ops.add('putMarker:$key:$marker');
    if (failOnPutMarkerCall != null && putMarkerCalls == failOnPutMarkerCall) {
      throw _InjectedStorageError('putRawMarker failed at call $putMarkerCalls');
    }
    data[key] = marker;
  }

  @override
  Future<void> deleteRaw(String key) async {
    ops.add('delete:$key');
    data.remove(key);
  }

  @override
  Future<void> deleteRange(String startKey, String endKey) async {
    ops.add('deleteRange:$startKey..$endKey');
    final keysToRemove = data.keys
        .where((k) => k.compareTo(startKey) >= 0 && k.compareTo(endKey) <= 0)
        .toList();
    for (final k in keysToRemove) {
      data.remove(k);
    }
  }
}

Uint8List _patternBytes(int length, {int seed = 0}) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 31 + seed) & 0xff;
  }
  return out;
}

void main() {
  group('ChunkMarker', () {
    test('parses legacy markers with and without totalBytes', () {
      final unsized = ChunkMarker.parse('chunks:3');
      expect(unsized.generation, 0);
      expect(unsized.count, 3);
      expect(unsized.totalBytes, isNull);
      expect(unsized.isLegacy, isTrue);

      final sized = ChunkMarker.parse('chunks:4:1024');
      expect(sized.generation, 0);
      expect(sized.count, 4);
      expect(sized.totalBytes, 1024);
      expect(sized.isLegacy, isTrue);
    });

    test('parses and formats versioned chunks2 markers', () {
      final marker = ChunkMarker.parse('chunks2:2:5:4096');
      expect(marker.generation, 2);
      expect(marker.count, 5);
      expect(marker.totalBytes, 4096);
      expect(marker.isLegacy, isFalse);
      expect(marker.format(), 'chunks2:2:5:4096');
    });

    test('rejects malformed markers cleanly', () {
      const invalid = [
        '',
        'chunks',
        'chunks:',
        'chunks:0',
        'chunks:-1',
        'chunks:1:-1',
        'chunks:1:2:3',
        'chunks:1:',
        'chunks: 1:2',
        'chunks:+1:2',
        'chunks2:0:1:10',
        'chunks2:1:0:10',
        'chunks2:1:2',
        'chunks2:1:2:-1',
        'chunks2:1:2:10:extra',
        'other:1:2:3',
      ];
      for (final raw in invalid) {
        expect(ChunkMarker.tryParse(raw), isNull, reason: 'tryParse($raw)');
        expect(() => ChunkMarker.parse(raw), throwsFormatException, reason: 'parse($raw)');
      }
    });
  });

  group('AtomicChunkStore', () {
    late FakeChunkStorageAdapter adapter;
    late AtomicChunkStore store;

    setUp(() {
      adapter = FakeChunkStorageAdapter();
      store = AtomicChunkStore(adapter, chunkSize: 16);
    });

    test('returns null when missing', () async {
      expect(await store.get('/support/missing.bin'), isNull);
    });

    test('writes and reads small files directly and cleans up chunks when shrinking', () async {
      const path = '/support/file.bin';

      // Empty payload
      await store.put(path, Uint8List(0));
      expect(await store.get(path), Uint8List(0));
      expect(adapter.data.keys, [path]);

      // Exact chunk boundary (still small, stored directly)
      final boundary = _patternBytes(16, seed: 1);
      await store.put(path, boundary);
      expect(await store.get(path), boundary);
      expect(adapter.data.keys, [path]);

      // Grow to multi-chunk
      final large = _patternBytes(40, seed: 2);
      await store.put(path, large);
      expect(await store.get(path), large);
      expect(adapter.data[path], 'chunks2:1:3:40');
      expect(adapter.data.containsKey('$path\u00001\u00000'), isTrue);
      expect(adapter.data.containsKey('$path\u00001\u00001'), isTrue);
      expect(adapter.data.containsKey('$path\u00001\u00002'), isTrue);

      // Overwrite with small file -> old chunks must be cleaned up
      final small = _patternBytes(7, seed: 3);
      await store.put(path, small);
      expect(await store.get(path), small);
      expect(adapter.data.keys, [path]);
    });

    test('multi-chunk round trip across boundary sizes', () async {
      for (final size in [17, 32, 33, 64, 75]) {
        final path = '/support/item_$size.bin';
        final bytes = _patternBytes(size, seed: size);
        await store.put(path, bytes);
        expect(await store.get(path), bytes, reason: 'size $size');
      }
    });

    test('reads legacy chunks:<n> and chunks:<n>:<total> markers and upgrades on overwrite', () async {
      const unsizedPath = '/support/legacy_unsized.bin';
      const sizedPath = '/support/legacy_sized.bin';
      final expected = _patternBytes(35, seed: 9);

      adapter.data[unsizedPath] = 'chunks:3';
      adapter.data['$unsizedPath\u00000'] = expected.sublist(0, 16);
      adapter.data['$unsizedPath\u00001'] = expected.sublist(16, 32);
      adapter.data['$unsizedPath\u00002'] = expected.sublist(32, 35);
      expect(await store.get(unsizedPath), expected);

      adapter.data[sizedPath] = 'chunks:3:35';
      adapter.data['$sizedPath\u00000'] = expected.sublist(0, 16);
      adapter.data['$sizedPath\u00001'] = expected.sublist(16, 32);
      adapter.data['$sizedPath\u00002'] = expected.sublist(32, 35);
      expect(await store.get(sizedPath), expected);

      // Overwrite legacy sized with new multi-chunk -> generation becomes 1, legacy chunks deleted
      final updated = _patternBytes(38, seed: 11);
      await store.put(sizedPath, updated);
      expect(await store.get(sizedPath), updated);
      expect(adapter.data[sizedPath], 'chunks2:1:3:38');
      expect(adapter.data.containsKey('$sizedPath\u00000'), isFalse);
      expect(adapter.data.containsKey('$sizedPath\u00001'), isFalse);
      expect(adapter.data.containsKey('$sizedPath\u00002'), isFalse);
      expect(adapter.data.containsKey('$sizedPath\u00001\u00000'), isTrue);
    });

    test('returns null if chunk is missing or assembled length mismatches marker', () async {
      const path = '/support/corrupt.bin';
      final bytes = _patternBytes(40, seed: 4);
      await store.put(path, bytes);

      // Missing chunk
      final savedChunk = adapter.data.remove('$path\u00001\u00001')!;
      expect(await store.get(path), isNull);
      adapter.data['$path\u00001\u00001'] = savedChunk;

      // Length mismatch (marker claims more bytes than chunks supply)
      adapter.data[path] = 'chunks2:1:3:41';
      expect(await store.get(path), isNull);

      // Length mismatch (marker claims fewer bytes than chunks supply)
      adapter.data[path] = 'chunks2:1:3:39';
      expect(await store.get(path), isNull);

      // Malformed marker
      adapter.data[path] = 'chunks2:bad';
      expect(await store.get(path), isNull);
    });

    test('mid-write crash during chunk upload preserves previous generation intact', () async {
      const path = '/support/model.onnx';
      final gen1 = _patternBytes(40, seed: 5);
      await store.put(path, gen1);

      final gen2 = _patternBytes(50, seed: 6);
      adapter.resetCounters();
      adapter.failOnPutBytesCall = 2; // fail on second chunk of gen 2

      await expectLater(
        store.put(path, gen2),
        throwsA(isA<_InjectedStorageError>()),
      );

      // Previous generation marker and bytes must still read back completely uncorrupted.
      expect(adapter.data[path], 'chunks2:1:3:40');
      expect(await store.get(path), gen1);
    });

    test('mid-write crash before committing new marker preserves previous generation intact', () async {
      const path = '/support/model.onnx';
      final gen1 = _patternBytes(40, seed: 7);
      await store.put(path, gen1);

      final gen2 = _patternBytes(50, seed: 8);
      adapter.resetCounters();
      adapter.failOnPutMarkerCall = 1; // all new chunks written, marker write fails

      await expectLater(
        store.put(path, gen2),
        throwsA(isA<_InjectedStorageError>()),
      );

      expect(adapter.data[path], 'chunks2:1:3:40');
      expect(await store.get(path), gen1);

      // A later successful write commits gen 2 and cleans up gen 1 chunks.
      adapter.resetCounters();
      await store.put(path, gen2);
      expect(adapter.data[path], 'chunks2:2:4:50');
      expect(await store.get(path), gen2);
      expect(adapter.data.containsKey('$path\u00001\u00000'), isFalse);
      expect(adapter.data.containsKey('$path\u00001\u00001'), isFalse);
      expect(adapter.data.containsKey('$path\u00001\u00002'), isFalse);
    });

    test('normal overwrite commits new generation and removes old generation chunks', () async {
      const path = '/support/doc.pdf';
      final gen1 = _patternBytes(45, seed: 10);
      final gen2 = _patternBytes(33, seed: 20);

      await store.put(path, gen1);
      expect(adapter.data[path], 'chunks2:1:3:45');
      expect(adapter.data.containsKey('$path\u00001\u00000'), isTrue);
      expect(adapter.data.containsKey('$path\u00001\u00001'), isTrue);
      expect(adapter.data.containsKey('$path\u00001\u00002'), isTrue);

      await store.put(path, gen2);
      expect(adapter.data[path], 'chunks2:2:3:33');
      expect(await store.get(path), gen2);

      // Old generation chunks must be absent.
      expect(adapter.data.containsKey('$path\u00001\u00000'), isFalse);
      expect(adapter.data.containsKey('$path\u00001\u00001'), isFalse);
      expect(adapter.data.containsKey('$path\u00001\u00002'), isFalse);

      // New generation chunks must be present.
      expect(adapter.data.containsKey('$path\u00002\u00000'), isTrue);
      expect(adapter.data.containsKey('$path\u00002\u00001'), isTrue);
      expect(adapter.data.containsKey('$path\u00002\u00002'), isTrue);
    });

    test('delete removes marker and all chunks without touching sibling keys', () async {
      const path = '/support/a';
      const siblingChild = '/support/a/b';
      const siblingPrefix = '/support/a2';

      await store.put(path, _patternBytes(40, seed: 1));
      await store.put(siblingChild, _patternBytes(20, seed: 2));
      await store.put(siblingPrefix, _patternBytes(10, seed: 3));

      await store.delete(path);

      expect(await store.get(path), isNull);
      expect(adapter.data.keys.where((k) => k == path || k.startsWith('$path\u0000')), isEmpty);
      expect(await store.get(siblingChild), _patternBytes(20, seed: 2));
      expect(await store.get(siblingPrefix), _patternBytes(10, seed: 3));
    });
  });
}
