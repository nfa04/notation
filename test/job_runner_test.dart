import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/student_context.dart';
import 'package:notes/ai/study_makers.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/jobs/job.dart';
import 'package:notes/jobs/job_runner.dart';
import 'package:notes/jobs/ready_jobs.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Makes nothing but the record of what it was asked. A call waits at [gate] when there is one, and fails for the kinds in [failing].
class _Makers implements StudyMakers {
  final calls = <MakerCall>[];
  final undone = <Made>[];
  final locked = <String>{};
  final failing = <MakerKind>{};

  /// Results that were used since: [undo] leaves them.
  final used = <MadeKind>{};
  Completer<void>? gate;
  var cancelled = 0;

  /// While set, whether a note may be read cannot be seen.
  var broken = false;

  /// How often it was asked.
  var checks = 0;

  @override
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress}) async {
    calls.add(call);
    final wait = gate;
    if (wait != null) {
      while (!wait.isCompleted && !(cancel?.cancelled ?? false)) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      if (cancel?.cancelled ?? false) cancelled++;
    }
    if (cancel?.cancelled ?? false) throw StateError('stopped');
    if (failing.contains(call.kind)) throw StateError('It did not work.');
    final kind = switch (call.kind) {
      MakerKind.quiz => MadeKind.quiz,
      MakerKind.exam => MadeKind.exam,
      MakerKind.cards => MadeKind.cards,
      MakerKind.summary || MakerKind.guide => MadeKind.text,
      MakerKind.weak => MadeKind.weak,
      MakerKind.sessions => MadeKind.sessions,
    };
    // (only what is made of note 'a' speaks of it)
    final secret = call.noteIds.contains('a');
    return Made(kind: kind, id: 'made${calls.length}', title: '${secret ? 'Secret biology' : 'Physics'} ${call.kind.name}', count: 3, noteIds: call.noteIds, text: secret ? 'mitochondria' : 'levers');
  }

  @override
  Future<bool> undo(Made made) async {
    if (used.contains(made.kind)) return false;
    undone.add(made);
    return true;
  }

  @override
  Future<Set<String>> readable(Set<String> noteIds) async {
    checks++;
    if (broken) throw StateError('database is closed');
    return noteIds.difference(locked);
  }
}

StudyJob _job(String id, {List<MakerKind> kinds = const [MakerKind.guide, MakerKind.cards, MakerKind.quiz], Set<String> notes = const {'a'}}) => StudyJob(
      id: id,
      title: 'Secret biology',
      startedAt: DateTime(2027),
      steps: [for (final k in kinds) JobStep(MakerCall(kind: k, noteIds: notes, title: 'Secret biology'), label: 'Secret biology ${k.name}')],
    );

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  expect(done(), isTrue);
}

List<JobStepState> _states(JobRunner r, String id) => [for (final s in r.job(id)!.steps) s.state];

void main() {
  late SettingsRepository settings;
  late _Makers makers;
  late StreamController<void> locks;
  late JobRunner runner;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    settings = SettingsRepository(db);
    makers = _Makers();
    locks = StreamController<void>.broadcast();
    addTearDown(locks.close);
    runner = JobRunner(makers: makers, settings: settings, lockChanges: locks.stream);
    addTearDown(runner.close);
  });

  Future<String> kept() async => await settings.get(JobRunner.settingsKey) ?? '';

  test('the jobs are kept under a key that does not sync', () => expect(syncedSetting(JobRunner.settingsKey), isFalse));

  test('a job runs its steps in order and says when it is done', () async {
    final finished = <String>[];
    runner.onFinished.listen((j) => finished.add(j.id));
    await runner.start(_job('j'));
    await _until(() => finished.isNotEmpty);
    expect(makers.calls.map((c) => c.kind), [MakerKind.guide, MakerKind.cards, MakerKind.quiz]);
    expect(_states(runner, 'j'), everyElement(JobStepState.done));
    expect(runner.stateOf('j'), JobState.finished);
    expect(await kept(), contains('made3'));
  });

  test('a failed step does not stop the others, and can be tried again', () async {
    makers.failing.add(MakerKind.cards);
    await runner.start(_job('j'));
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(_states(runner, 'j'), [JobStepState.done, JobStepState.failed, JobStepState.done]);
    expect(runner.job('j')!.steps[1].problem, contains('It did not work.'));
    makers.failing.clear();
    await runner.retry('j', 1);
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(_states(runner, 'j'), everyElement(JobStepState.done));
    expect(makers.calls.length, 4);
  });

  test('two jobs queue', () async {
    makers.gate = Completer<void>();
    await runner.start(_job('a'));
    await runner.start(_job('b'));
    await _until(() => makers.calls.length == 1);
    expect(runner.stateOf('a'), JobState.running);
    expect(runner.stateOf('b'), JobState.queued);
    final gate = makers.gate!;
    makers.gate = null;
    gate.complete();
    await _until(() => runner.stateOf('b') == JobState.finished);
    expect(makers.calls.length, 6);
  });

  test('stop keeps what is done, resume goes on with the rest', () async {
    makers.gate = Completer<void>();
    await runner.start(_job('j'));
    await _until(() => makers.calls.length == 1);
    await runner.stop('j');
    await _until(() => runner.job('j')!.steps.first.state == JobStepState.waiting);
    expect(runner.stateOf('j'), JobState.paused);
    expect(makers.calls.length, 1);
    makers.gate = null;
    await runner.resume('j');
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(_states(runner, 'j'), everyElement(JobStepState.done));
  });

  test('undo takes back what was made and leaves what was used', () async {
    await runner.start(_job('j'));
    await _until(() => runner.stateOf('j') == JobState.finished);
    makers.used.add(MadeKind.cards);
    final result = await runner.undo('j');
    expect(result.undone, 2);
    expect(result.left.single.name, 'Secret biology cards');
    expect(result.left.single.why, isNotEmpty);
    expect(_states(runner, 'j'), [JobStepState.skipped, JobStepState.done, JobStepState.skipped]);
    // (and undone steps are not made again)
    await runner.resume('j');
    expect(makers.calls.length, 3);
  });

  test('sessions wait for the approval', () async {
    await runner.start(_job('j', kinds: [MakerKind.weak, MakerKind.sessions]));
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(_states(runner, 'j'), [JobStepState.done, JobStepState.needsApproval]);
    await runner.approved('j', 1);
    expect(_states(runner, 'j'), everyElement(JobStepState.done));
  });

  test('after a restart nothing runs by itself', () async {
    makers.gate = Completer<void>();
    await runner.start(_job('j'));
    await _until(() => makers.calls.length == 1);
    await runner.close();
    final again = _Makers();
    final next = JobRunner(makers: again, settings: settings);
    addTearDown(next.close);
    await next.ready;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(next.stateOf('j'), JobState.paused);
    expect(again.calls, isEmpty);
    await next.resume('j');
    await _until(() => next.stateOf('j') == JobState.finished);
    expect(again.calls.length, 3);
  });

  test('a note locked in the middle is skipped and its words are gone from what is stored', () async {
    makers.gate = Completer<void>();
    final job = _job('j');
    job.steps.add(JobStep(const MakerCall(kind: MakerKind.summary, noteIds: {'b'}), label: 'Physics'));
    await runner.start(job);
    await _until(() => makers.calls.length == 1);
    expect(await kept(), contains('Secret biology'));
    makers.locked.add('a');
    makers.gate = null;
    locks.add(null);
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(makers.cancelled, 1, reason: 'the step under way is cancelled');
    expect(_states(runner, 'j'), [JobStepState.skipped, JobStepState.skipped, JobStepState.skipped, JobStepState.done]);
    expect(makers.calls.map((c) => c.noteIds), [{'a'}, {'b'}]);
    await runner.close();
    expect(await kept(), isNot(contains('Secret biology')));
    expect(await kept(), contains('Physics summary'), reason: 'what was made of the other note stays as it is');
    expect(jobName(runner.job('j')!), isNotEmpty);
    expect(stepName(runner.job('j')!.steps.first), isNotEmpty);
  });

  test('what was made of a note loses its words when the note is locked', () async {
    await runner.start(_job('j'));
    await _until(() => runner.stateOf('j') == JobState.finished);
    makers.locked.add('a');
    await runner.check();
    expect(await kept(), isNot(contains('Secret biology')));
    expect(await kept(), isNot(contains('mitochondria')));
    expect(runner.job('j')!.steps.first.made!.id, 'made1', reason: 'it can still be undone');
  });

  test('a note locked while the app was closed is taken out when the jobs are read', () async {
    await runner.start(_job('j'));
    await _until(() => runner.stateOf('j') == JobState.finished);
    await runner.close();
    expect(await kept(), contains('Secret biology'));
    final next = JobRunner(makers: _Makers()..locked.add('a'), settings: settings);
    addTearDown(next.close);
    await next.ready;
    expect(await kept(), isNot(contains('Secret biology')), reason: 'gone from what is stored, not only from memory');
    expect(await kept(), isNot(contains('mitochondria')));
    expect(next.job('j')!.title, isEmpty);
    expect(next.job('j')!.steps.first.label, isEmpty);
  });

  test('a step about several notes goes on without the locked one', () async {
    makers.locked.add('a');
    await runner.start(_job('j', kinds: [MakerKind.cards, MakerKind.quiz], notes: {'a', 'b'}));
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(makers.calls.map((c) => c.noteIds), everyElement({'b'}));
    expect(runner.job('j')!.steps.map((s) => s.label), everyElement(isEmpty));
  });

  group('when it cannot be seen whether a note is locked', () {
    test('no job starts, and nothing of it is stored', () async {
      makers.broken = true;
      await expectLater(runner.start(_job('j')), throwsStateError);
      expect(runner.jobs, isEmpty);
      expect(await kept(), isEmpty);
      expect(makers.calls, isEmpty);
    });

    test('kept jobs are not shown until a check works, and keep their words', () async {
      await runner.start(_job('j'));
      await _until(() => runner.stateOf('j') == JobState.finished);
      await runner.close();
      final flaky = _Makers()..broken = true;
      final changes = StreamController<void>.broadcast();
      addTearDown(changes.close);
      final next = JobRunner(makers: flaky, settings: settings, lockChanges: changes.stream);
      addTearDown(next.close);
      await next.ready;
      expect(next.jobs, isEmpty);
      // (another job is stored beside it, which does not lose the held one)
      await next.start(_job('k', notes: {}));
      expect(await kept(), contains('"id":"j"'));
      expect(await kept(), contains('Secret biology'));
      flaky.broken = false;
      changes.add(null);
      await _until(() => next.job('j') != null);
      expect(next.job('j')!.title, 'Secret biology');
    });

    test('a step that fails then is failed, not skipped', () async {
      makers.gate = Completer<void>();
      await runner.start(_job('j', kinds: [MakerKind.guide]));
      await _until(() => makers.calls.length == 1);
      makers
        ..failing.add(MakerKind.guide)
        ..broken = true;
      makers.gate!.complete();
      await _until(() => runner.job('j')!.steps.single.state == JobStepState.failed);
    });
  });

  test('a note the words came from hides them when locked, and skips no step', () async {
    final job = StudyJob(id: 'j', title: 'Secret biology', startedAt: DateTime(2027), drew: {'x'}, steps: [JobStep(const MakerCall(kind: MakerKind.cards, noteIds: {'a'}), label: 'Secret biology cards')]);
    expect(StudyJob.fromJson(job.toJson())!.drew, {'x'});
    expect(StudyJob.fromJson(job.toJson()..remove('drew'))!.drew, isEmpty);
    makers.locked.add('x');
    await runner.start(job);
    await _until(() => runner.stateOf('j') == JobState.finished);
    expect(runner.job('j')!.title, isEmpty);
    expect(runner.job('j')!.steps.single.label, isEmpty);
    expect(runner.job('j')!.steps.single.state, JobStepState.done);
    expect(makers.calls.single.noteIds, {'a'});
  });

  test('only changes of notes a job is about are looked at, several at once', () async {
    final changes = StreamController<String>.broadcast();
    addTearDown(changes.close);
    final next = JobRunner(makers: makers, noteChanges: changes.stream, gather: const Duration(milliseconds: 20));
    addTearDown(next.close);
    await next.start(_job('j'));
    await _until(() => next.stateOf('j') == JobState.finished);
    final before = makers.checks;
    changes.add('other');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(makers.checks, before);
    changes
      ..add('a')
      ..add('a')
      ..add('a');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(makers.checks, before + 1);
  });

  group('ready jobs', () {
    final now = DateTime(2027, 1, 10, 9);
    const weak = [WeakPlace(noteId: 'b', title: 'B', recall: 0.4), WeakPlace(noteId: 'z', title: 'Z', recall: 0.1)];
    List<MakerKind> kinds(StudyJob? j) => [for (final s in j!.steps) s.call.kind];

    test('prepare for an exam', () {
      final job = examJob(now: now, notes: {'a', 'b'}, course: 'Biology', examDay: DateTime(2027, 2, 1), weak: weak);
      expect(kinds(job), [MakerKind.weak, MakerKind.guide, MakerKind.cards, MakerKind.quiz, MakerKind.exam, MakerKind.sessions]);
      expect(job!.steps[3].call.noteIds, {'b'});
      expect(job.kind, JobKind.exam);
      expect(kinds(examJob(now: now, notes: {'a'})), [MakerKind.weak, MakerKind.guide, MakerKind.cards, MakerKind.exam]);
      expect(kinds(examJob(now: now, notes: {'a'}, examDay: DateTime(2027, 1, 1))), isNot(contains(MakerKind.sessions)));
      expect(examJob(now: now, notes: {}), isNull);
    });

    test('every step can be stored and read back, also with a long course name', () {
      final job = examJob(now: now, notes: {'a'}, course: 'Biology ' * 40, examDay: DateTime(2027, 2, 1), weak: weak)!;
      expect(StudyJob.fromJson(job.toJson())!.steps.length, job.steps.length);
    });

    test('catch up on a lecture, and a study set', () {
      expect(kinds(lectureJob(now: now, notes: {'a'})), [MakerKind.summary, MakerKind.cards, MakerKind.quiz]);
      expect(kinds(studySetJob(now: now, noteId: 'a', title: 'Cells')), [MakerKind.guide, MakerKind.cards, MakerKind.quiz]);
      expect(lectureJob(now: now, notes: {}), isNull);
      expect(studySetJob(now: now, noteId: ''), isNull);
    });

    test('weekly review', () {
      expect(kinds(weeklyJob(now: now, weak: weak, examDay: DateTime(2027, 2, 1))), [MakerKind.weak, MakerKind.quiz, MakerKind.sessions]);
      expect(weeklyJob(now: now, weak: weak)!.steps[1].call.noteIds, {'z', 'b'});
      expect(kinds(weeklyJob(now: now, notes: {'a'})), [MakerKind.weak]);
      expect(weeklyJob(now: now), isNull);
    });
  });
}
