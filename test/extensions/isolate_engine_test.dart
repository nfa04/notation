import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/extensions/isolate_engine.dart';
import 'package:notes/extensions/script_engine.dart';

/// A script run on an isolate of its own: what comes back, how the calls into the app travel, and the limits (memory, time of a piece,
/// time of the whole run) with the isolate gone after each of them. Skipped only where QuickJS is not there, like the other extension tests.
void main() {
  final skip = QuickJsEngine.available ? null : 'the script engine is not here';

  // a prelude of the kind the host has: __host(name, payload) answers text, hostCall wraps it
  const prelude = 'async function hostCall(name, payload) { return await __host(name, payload === undefined ? null : JSON.stringify(payload)); }';

  Future<String> run(
    String script,
    String call, {
    Future<String> Function(String, String?)? host,
    List<String>? log,
    Duration overall = const Duration(seconds: 5),
    int memoryBytes = 32 * 1024 * 1024,
    Duration pieceTimeout = const Duration(milliseconds: 1500),
  }) =>
      runInIsolate(
        prelude: prelude,
        script: script,
        scriptName: 'main.js',
        call: call,
        host: host ?? (n, p) async => '{}',
        onConsole: (l) => log?.add(l),
        overall: overall,
        memoryBytes: memoryBytes,
        pieceTimeout: pieceTimeout,
      );

  test('what the call evaluates to comes back as text, also from a promise', () async {
    expect(await run('function f(a) { return a * 2; }', 'f(21)'), '42');
    expect(await run('async function f() { return "later"; }', 'f()'), 'later');
    expect(await run('', '"x".repeat(3)'), 'xxx');
  }, skip: skip);

  test('console output reaches the app, in order', () async {
    final log = <String>[];
    await run('console.log("one"); console.log("two");', '1', log: log);
    expect(log.length, 2);
    expect(log.first, contains('one'));
    expect(log.last, contains('two'));
  }, skip: skip);

  test('a call into the app is done there and its answer goes back to the script', () async {
    final asked = <(String, String?)>[];
    final out = await run(
      'async function f() { const a = await hostCall("note.get"); const b = await hostCall("echo", {n: 2}); return a + "|" + b; }',
      'f()',
      host: (name, payload) async {
        asked.add((name, payload));
        return name == 'echo' ? 'echo:$payload' : 'the note';
      },
    );
    expect(out, 'the note|echo:{"n":2}');
    expect(asked, [('note.get', null), ('echo', '{"n":2}')]);
  }, skip: skip);

  test('many calls at once each get their own answer', () async {
    final out = await run(
      'async function f() { const rs = await Promise.all([1,2,3,4,5,6,7,8].map(i => hostCall("n", {i}))); return rs.join(","); }',
      'f()',
      host: (name, payload) async {
        // (answered in the opposite order of asking)
        final i = int.parse(RegExp(r'\d+').firstMatch(payload!)!.group(0)!);
        await Future<void>.delayed(Duration(milliseconds: (9 - i) * 5));
        return 'r$i';
      },
    );
    expect(out, 'r1,r2,r3,r4,r5,r6,r7,r8');
  }, skip: skip);

  test('a host call that fails gives the script an error text instead of hanging it', () async {
    final out = await run(
      'async function f() { return await hostCall("boom"); }',
      'f()',
      host: (name, payload) async => throw StateError('no'),
    );
    expect(out, contains('Something went wrong'));
    expect(out, contains('no'));
  }, skip: skip);

  test('a script that throws, or has a syntax error, or calls what is not there, is an error with its reason', () async {
    await expectLater(run('function f() { throw new Error("bad thing"); }', 'f()'), throwsA(isA<Exception>().having((e) => '$e', 'text', contains('bad thing'))));
    await expectLater(run('function (', '1'), throwsA(isA<Exception>()));
    await expectLater(run('', 'missing()'), throwsA(isA<Exception>()));
    await expectLater(run('async function f() { throw new Error("later bad"); }', 'f()'), throwsA(isA<Exception>().having((e) => '$e', 'text', contains('later bad'))));
  }, skip: skip);

  test('the script has no file, network, process or require to reach for', () async {
    final out = await run('', 'JSON.stringify([typeof require, typeof process, typeof fetch, typeof XMLHttpRequest, typeof Deno, typeof window, typeof globalThis.fs])');
    expect(out, '["undefined","undefined","undefined","undefined","undefined","undefined","undefined"]');
  }, skip: skip);

  test('a piece of script that loops for ever is stopped by the time limit of a piece, quickly', () async {
    final sw = Stopwatch()..start();
    await expectLater(run('function f() { while (true) {} }', 'f()', pieceTimeout: const Duration(milliseconds: 300), overall: const Duration(seconds: 10)), throwsA(isA<Exception>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 8)));
  }, skip: skip);

  test('a run that waits longer than the whole time allowed is ended, also when the script itself is quiet', () async {
    final sw = Stopwatch()..start();
    await expectLater(
      run('async function f() { await hostCall("slow"); return "done"; }', 'f()', host: (n, p) => Completer<String>().future, overall: const Duration(milliseconds: 500)),
      throwsA(isA<Exception>()),
    );
    expect(sw.elapsed, lessThan(const Duration(seconds: 8)), reason: 'the whole run is cut off at its time (plus a short grace), not left waiting');
  }, skip: skip);

  test('memory over the limit is an error, not a crash of the app', () async {
    await expectLater(
      run('function f() { const a = []; for (let i = 0; i < 1e7; i++) a.push("x".repeat(1000) + i); return a.length; }', 'f()', memoryBytes: 8 * 1024 * 1024, overall: const Duration(seconds: 10)),
      throwsA(isA<Exception>()),
    );
    // and the next run is fine
    expect(await run('', '1+1'), '2');
  }, skip: skip);

  test('deep recursion is an error, not a crash', () async {
    await expectLater(run('function f(n) { return f(n + 1) + 1; }', 'f(0)'), throwsA(isA<Exception>()));
  }, skip: skip);

  test('the isolate is gone after a run: nothing is left that keeps calling the app', () async {
    var calls = 0;
    await expectLater(
      run(
        // (asks the app again and again, and never answers: the run is cut at its time)
        'async function f() { while (true) { await hostCall("tick"); } }',
        'f()',
        host: (n, p) async {
          calls++;
          return 'ok';
        },
        overall: const Duration(milliseconds: 400),
        pieceTimeout: const Duration(milliseconds: 400),
      ),
      throwsA(isA<Exception>()),
    );
    final at = calls;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(calls, at, reason: 'no calls after the run ended');
  }, skip: skip);

  test('runs do not share anything: a global of one is not there in the next', () async {
    await run('globalThis.secret = 42;', '1');
    expect(await run('', 'typeof globalThis.secret'), 'undefined');
  }, skip: skip);
}
