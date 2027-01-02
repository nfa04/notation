import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/repo_changes.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/home_widgets/widget_data.dart';
import 'package:notes/navigation/navigation_requests.dart';

class _FakeTasks implements TaskRepository {
  List<Task> all = [];
  @override
  Future<List<Task>> listTasks() async => all;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  group('launch actions', () {
    test('the widget links map to the right requests', () {
      expect(parseLaunchAction(Uri.parse('notation://widget/new'))?.kind, LaunchActionKind.newNote);
      expect(parseLaunchAction(Uri.parse('notation://widget/search'))?.kind, LaunchActionKind.search);
      final task = parseLaunchAction(Uri.parse('notation://widget/task?id=abc'));
      expect(task?.kind, LaunchActionKind.task);
      expect(task?.id, 'abc');
      expect(parseLaunchAction(Uri.parse('notation://widget/task'))?.id, isNull);
    });

    test('other links are not launch actions', () {
      expect(parseLaunchAction(Uri.parse('notation://capture')), isNull);
      expect(parseLaunchAction(Uri.parse('notation://widget/other')), isNull);
      expect(parseLaunchAction(Uri.parse('notation://widget')), isNull);
      expect(parseLaunchAction(Uri.parse('https://widget/new')), isNull);
    });

    test('a published launch action reaches the listener', () async {
      final nav = NavigationRequests();
      final got = <NavigationRequest>[];
      nav.requests.listen(got.add);
      nav.publish(parseLaunchAction(Uri.parse('notation://widget/search'))!);
      await Future<void>.delayed(Duration.zero);
      expect((got.single as LaunchActionRequest).kind, LaunchActionKind.search);
    });
  });

  group('WidgetData', () {
    final at = DateTime(2026, 12, 2, 23, 59); // (just before midnight: the day is the local one)

    test("writes today's open tasks, overdue ones, and tomorrow's; not done, undated or later ones", () {
      final json = jsonDecode(WidgetData.encode([
        Task(id: 'a', title: 'today', dueDate: DateTime(2026, 12, 2)),
        Task(id: 'b', title: 'overdue', dueDate: DateTime(2026, 11, 30)),
        Task(id: 'c', title: 'tomorrow', dueDate: DateTime(2026, 12, 3)),
        Task(id: 'd', title: 'later', dueDate: DateTime(2026, 12, 4)),
        const Task(id: 'e', title: 'undated'),
        Task(id: 'f', title: 'done', dueDate: DateTime(2026, 12, 2), done: true),
      ], at)) as Map;
      expect(json['day'], '2026-12-02');
      expect([for (final t in json['tasks'] as List) t['id']], ['a', 'b', 'c']);
      expect((json['tasks'] as List).first['due'], '2026-12-02');
      expect(json['more'], 0);
    });

    test('a long list is cut and counted', () {
      final many = [for (var i = 0; i < 25; i++) Task(id: '$i', title: 't$i', dueDate: DateTime(2026, 12, 2))];
      final json = jsonDecode(WidgetData.encode(many, at)) as Map;
      expect(json['tasks'], hasLength(WidgetData.maxTasks));
      expect(json['more'], 5);
    });

    test('the day changes at local midnight', () {
      expect((jsonDecode(WidgetData.encode([], DateTime(2026, 12, 3, 0, 0))) as Map)['day'], '2026-12-03');
    });

    test('writes at the start and after a change of the tasks, not after other changes', () async {
      final repo = _FakeTasks()..all = [Task(id: 'a', title: 'x', dueDate: DateTime(2026, 12, 2))];
      final hub = RepoChanges();
      final sent = <String>[];
      final data = WidgetData(repo, changes: hub.stream, now: () => at, send: (j) async => sent.add(j), supported: true, delay: const Duration(milliseconds: 5));
      Future<void> until(int writes) async {
        for (var i = 0; i < 500 && sent.length < writes; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      data.start();
      await until(1);
      expect(sent, hasLength(1));
      repo.all = [];
      hub.announce(RepoKind.note);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(sent, hasLength(1));
      hub.announce(RepoKind.task);
      hub.announce(RepoKind.task); // (two quick changes: one write)
      await until(2);
      await Future<void>.delayed(const Duration(milliseconds: 30)); // (a second write would come now)
      expect(sent, hasLength(2));
      expect((jsonDecode(sent.last) as Map)['tasks'], isEmpty);
      data.dispose();
      hub.announce(RepoKind.task);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(sent, hasLength(2));
    });

    test('does nothing where there are no widgets', () async {
      final hub = RepoChanges();
      final sent = <String>[];
      final data = WidgetData(_FakeTasks(), changes: hub.stream, send: (j) async => sent.add(j), supported: false, delay: Duration.zero);
      data.start();
      hub.announce(RepoKind.task);
      await data.publish();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent, isEmpty);
    });

    test('is off on this machine by default (not a phone)', () {
      for (final p in [TargetPlatform.linux, TargetPlatform.macOS, TargetPlatform.windows]) {
        debugDefaultTargetPlatformOverride = p;
        expect(WidgetData(_FakeTasks()).supported, isFalse, reason: '$p');
      }
      // (the look of a phone on a desktop, as the phone-layout tests draw it, is no phone: it has no home screen, and reading the tasks there
      // kept the database busy past the end of those tests)
      for (final p in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = p;
        expect(WidgetData(_FakeTasks()).supported, isFalse, reason: '$p look on a desktop');
      }
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
