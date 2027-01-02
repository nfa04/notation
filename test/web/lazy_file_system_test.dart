// The files of a browser, loaded when they are wanted. The rule under test: a file that is not loaded is never empty and never gone.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/util/not_loaded.dart';
import 'package:notes/web/lazy_file_system.dart';

void main() {
  late Map<String, Uint8List> store;
  late List<String> reads;
  late List<ContentNotLoadedError> failures;
  late LazyFileSystem fs;
  /// What the store has as it is: nothing else may be let go of.
  late Map<String, int> kept;

  Uint8List bytes(int n, [int v = 7]) => Uint8List(n)..fillRange(0, n, v);

  /// A file that is in the store and announced, not loaded.
  File there(String path, int length, [int v = 7]) {
    store[path] = bytes(length, v);
    fs.addUnloaded(path, length);
    kept[path] = fs.signature(path);
    return fs.file(path);
  }

  setUp(() {
    store = {};
    reads = [];
    failures = [];
    kept = {};
    fs = LazyFileSystem(MemoryFileSystem(), budget: 250)
      ..reader = (path) async {
        reads.add(path);
        return store[path];
      }
      ..onFailure = failures.add
      ..mayEvict = (path) => kept[path] == fs.signature(path);
    fs.directory('/support').createSync();
  });

  test('a file that is not loaded has its size and is listed, and nothing is read for that', () async {
    final f = there('/support/a', 100);
    expect(await f.exists(), isTrue);
    expect(await f.length(), 100);
    expect(f.lengthSync(), 100);
    expect((await f.stat()).size, 100);
    expect(f.statSync().size, 100);
    expect((await fs.stat('/support/a')).size, 100);
    final listed = fs.directory('/support').listSync().single as File;
    expect(listed.lengthSync(), 100);
    expect(reads, isEmpty);
  });

  test('the reads that wait load the file, once for two who ask together', () async {
    final f = there('/support/a', 100);
    final both = await Future.wait([f.readAsBytes(), f.readAsBytes()]);
    expect(both, [bytes(100), bytes(100)]);
    expect(reads, ['/support/a']);
    final streamed = await there('/support/b', 3).openRead().expand((c) => c).toList();
    expect(streamed, [7, 7, 7]);
  });

  test('a read that cannot wait throws its own error, not a FileSystemException, and the next try finds the file', () async {
    final f = there('/support/a', 100);
    Object? thrown;
    try {
      try {
        f.readAsBytesSync();
      } on FileSystemException {
        fail('it must not look like a missing file');
      }
    } on ContentNotLoadedError catch (e) {
      thrown = e;
    }
    expect('$thrown', contains('/support/a'));
    expect(failures, hasLength(1));
    await Future<void>.delayed(Duration.zero);
    expect(f.readAsBytesSync(), bytes(100));
    expect(() => there('/support/b', 5).copySync('/support/c'), throwsA(isA<ContentNotLoadedError>()));
    expect(fs.file('/support/c').existsSync(), isFalse);
  });

  test('what the store gives back has to be the file: a short one, another one or none is an error', () async {
    final f = there('/support/a', 100);
    store['/support/a'] = bytes(40);
    await expectLater(f.readAsBytes(), throwsA(isA<ContentNotLoadedError>()));
    store.remove('/support/a');
    await expectLater(f.readAsBytes(), throwsA(isA<ContentNotLoadedError>()));
    fs.reader = (path) async => throw StateError('disk');
    await expectLater(f.readAsString(), throwsA(isA<ContentNotLoadedError>()));
    expect([for (final e in failures) e.gone], [false, true, false], reason: 'short, not there, not readable');
    expect(f.lengthSync(), 100);
    expect(fs.isLoaded('/support/a'), isFalse);
    expect(failures, hasLength(3));
  });

  test('a file the store does not have is said to be missing also to a read that cannot wait, until it is announced again', () async {
    final f = there('/support/a', 3);
    store.remove('/support/a');
    ContentNotLoadedError at() {
      try {
        f.readAsBytesSync();
      } on ContentNotLoadedError catch (e) {
        return e;
      }
      fail('it was read');
    }

    expect(at().gone, isFalse, reason: 'not known yet');
    await Future<void>.delayed(Duration.zero);
    expect(at().gone, isTrue);
    await Future<void>.delayed(Duration.zero);
    there('/support/a', 3);
    expect(at().gone, isFalse);
  });

  test('a file written or announced anew while it is being read keeps what is newer', () async {
    final gate = Completer<Uint8List>();
    there('/support/a', 3);
    fs.reader = (path) => gate.future;
    final reading = fs.file('/support/a').readAsBytes();
    await fs.file('/support/a').writeAsBytes([1, 2]);
    gate.complete(bytes(3));
    expect(await reading, [1, 2]);
  });

  test('append, copy and rename load first; writing anew does not', () async {
    final a = there('/support/a', 3);
    await a.writeAsString('x', mode: FileMode.append);
    expect(await a.readAsBytes(), [7, 7, 7, ...utf8.encode('x')]);
    await there('/support/b', 2).copy('/support/b2');
    expect(await fs.file('/support/b2').readAsBytes(), [7, 7]);
    await there('/support/c', 2).rename('/support/c2');
    expect(fs.file('/support/c').existsSync(), isFalse);
    expect(await fs.file('/support/c2').readAsBytes(), [7, 7]);
    reads.clear();
    await there('/support/d', 2).writeAsBytes([9]);
    expect(await fs.file('/support/d').readAsBytes(), [9]);
    expect(reads, isEmpty);
    final handle = await there('/support/e', 2).open(mode: FileMode.append);
    expect(await handle.length(), 2);
    await handle.close();
    there('/support/dir/f', 2);
    await fs.directory('/support/dir').rename('/support/moved');
    expect(await fs.file('/support/moved/f').readAsBytes(), [7, 7]);
  });

  test('beyond the budget the oldest go again, and keep their size and signature', () async {
    final a = there('/support/a', 100), b = there('/support/b', 100), c = there('/support/c', 100);
    await a.readAsBytes();
    await b.readAsBytes();
    expect(fs.isLoaded('/support/a'), isTrue);
    await c.readAsBytes();
    expect([for (final p in ['a', 'b', 'c']) fs.isLoaded('/support/$p')], [false, true, true]);
    expect(a.lengthSync(), 100);
    expect(fs.signature('/support/a'), kept['/support/a'], reason: 'letting go is not a change');
    expect(await a.readAsBytes(), bytes(100));
  });

  test('a file that does not count pushes no other out', () async {
    fs.counts = (path) => !path.endsWith('.bin');
    final a = there('/support/a', 100);
    await a.readAsBytes();
    await there('/support/w.bin', 10000).readAsBytes();
    await there('/support/b', 100).readAsBytes();
    expect(fs.isLoaded('/support/a'), isTrue);
  });

  test('what is changed and not kept yet, held, or open with a handle is never let go', () async {
    fs.budget = 0;
    final changed = there('/support/changed', 10);
    await changed.writeAsBytes(bytes(10, 1)); // (same size, perhaps the same millisecond: still a change)
    final held = there('/support/held', 10);
    final release = await fs.hold(['/support/held', '/support/gone']);
    await (await there('/support/open', 10).open()).close();
    await there('/support/last', 10).readAsBytes();
    fs.trim();
    expect([for (final p in ['changed', 'held', 'open']) fs.isLoaded('/support/$p')], [true, true, true]);
    expect(held.readAsBytesSync(), bytes(10));
    release();
    await there('/support/after', 1).readAsBytes(); // (the one used last stays, so another is used)
    expect(fs.isLoaded('/support/held'), isFalse);
    expect(changed.readAsBytesSync(), bytes(10, 1));
  });

  test('a file another tab replaced or deleted is an error until this tab hears of it', () async {
    final a = there('/support/a', 3);
    store['/support/a'] = bytes(5); // (replaced there)
    await expectLater(a.readAsBytes(), throwsA(isA<ContentNotLoadedError>()));
    fs.addUnloaded('/support/a', 5); // (heard of)
    expect(await a.readAsBytes(), bytes(5));
  });

  test('a deleted file is gone, and a file of unknown size is taken as it comes', () async {
    final a = there('/support/a', 3);
    await a.delete();
    expect(a.existsSync(), isFalse);
    store['/support/w'] = bytes(9);
    fs.addUnloaded('/support/w', null);
    expect(await fs.file('/support/w').readAsBytes(), bytes(9));
    expect(await fs.readThrough('/support/w'), bytes(9));
  });
}
