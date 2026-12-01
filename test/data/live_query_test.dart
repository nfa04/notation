import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/live_query.dart';
import 'package:notes/data/repo_changes.dart';

const _wait = Duration(milliseconds: 20);

Future<void> _settle([int times = 3]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>.delayed(_wait * 3);
  }
}

void main() {
  late RepoChanges hub;
  setUp(() => hub = RepoChanges());

  LiveQuery<int> make({required Future<int> Function() query, List<int>? results, Set<RepoKind> kinds = const {RepoKind.note}, bool Function(RepoChange)? relevant}) =>
      LiveQuery<int>(hub: hub, debounce: _wait, query: query, onResult: (v) => results?.add(v), relevant: relevant ?? LiveQuery.ofKinds(kinds));

  test('runs once on start and not again for a change of another kind', () async {
    var runs = 0;
    final q = make(query: () async => ++runs)..start();
    await _settle();
    expect(runs, 1);
    hub.announce(RepoKind.task);
    await _settle();
    expect(runs, 1);
    q.dispose();
  });

  test('start(runNow: false) waits for the first change', () async {
    var runs = 0;
    final q = make(query: () async => ++runs)..start(runNow: false);
    await _settle();
    expect(runs, 0);
    hub.announce(RepoKind.note, ['a']);
    await _settle();
    expect(runs, 1);
    q.dispose();
  });

  test('a burst of changes gives one run', () async {
    var runs = 0;
    final results = <int>[];
    final q = make(query: () async => ++runs, results: results)..start(runNow: false);
    for (var i = 0; i < 500; i++) {
      hub.announce(RepoKind.note, ['n$i']);
    }
    await _settle();
    expect(runs, 1);
    expect(results, [1]);
    q.dispose();
  });

  test('the relevance filter can look at the ids', () async {
    var runs = 0;
    final q = make(query: () async => ++runs, relevant: (c) => c.kind == RepoKind.note && c.ids.contains('mine'))..start(runNow: false);
    hub.announce(RepoKind.note, ['other']);
    await _settle();
    expect(runs, 0);
    hub.announce(RepoKind.note, ['mine']);
    await _settle();
    expect(runs, 1);
    q.dispose();
  });

  test('never two queries at once: changes during a run give one more run after it', () async {
    var running = 0, maxRunning = 0, runs = 0;
    final gate = Completer<void>();
    final q = make(query: () async {
      runs++;
      running++;
      if (running > maxRunning) maxRunning = running;
      if (runs == 1) await gate.future;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      running--;
      return runs;
    })
      ..start();
    await _settle(1);
    expect(runs, 1);
    for (var i = 0; i < 5; i++) {
      hub.announce(RepoKind.note); // (arrive while the first run is still waiting)
      await Future<void>.delayed(_wait * 2);
    }
    expect(runs, 1);
    gate.complete();
    await _settle();
    expect(runs, 2); // (the five changes while it ran are one more run)
    expect(maxRunning, 1);
    q.dispose();
  });

  test('nothing runs or is delivered after dispose, and a pending debounce is cancelled', () async {
    var runs = 0;
    final results = <int>[];
    final q = make(query: () async => ++runs, results: results)..start();
    await _settle();
    expect(results, [1]);
    hub.announce(RepoKind.note);
    q.dispose(); // (before the debounce is over)
    await _settle();
    expect(runs, 1);
    hub.announce(RepoKind.note);
    await _settle();
    expect(runs, 1);
    unawaited(q.refresh());
    await _settle(1);
    expect(runs, 1);
    expect(q.isDisposed, isTrue);
  });

  test('a result that arrives after dispose is dropped', () async {
    final gate = Completer<int>();
    final results = <int>[];
    final q = make(query: () => gate.future, results: results)..start();
    await _settle(1);
    q.dispose();
    gate.complete(7);
    await _settle();
    expect(results, isEmpty);
  });

  test('a failing query goes to onError and the next change runs it again', () async {
    var runs = 0;
    final errors = <Object>[];
    final results = <int>[];
    final q = LiveQuery<int>(
      hub: hub,
      debounce: _wait,
      query: () async {
        if (++runs == 1) throw StateError('boom');
        return runs;
      },
      onResult: results.add,
      relevant: LiveQuery.ofKinds(const {RepoKind.note}),
      onError: (e, s) => errors.add(e),
    )..start();
    await _settle();
    expect(errors, hasLength(1));
    hub.announce(RepoKind.note);
    await _settle();
    expect(results, [2]);
    q.dispose();
  });
}
